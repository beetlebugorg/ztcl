# The graph DSL: ops, layers, nets, losses, rewrite rules, and grad.
#
# A graph is a Tcl dict, so a model is data:
#   nodes   a list of {id op inputs attrs} in evaluation order
#   out     the ids of the results
#   names   one name for each result
#   params  a dict of parameter names and tensors
#   dtype   the dtype of the constants
#   code    a lambda made from the nodes (see `graph script`)
#
# `op` adds a word to the vocabulary: a forward script on tensors and one
# gradient script for each input. A gradient script is written in the same
# vocabulary: each op word adds a node and gives its id. So `grad` is a
# transform from a graph to a graph (reverse mode), and its result goes
# through the same rewrite rules, code generator, and runner as a net.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ai {
    variable OP        ;# op name -> dict {params forward grads}
    variable B         ;# the graph under construction
    variable L         ;# the net under construction
    variable LOSS      ;# loss name -> {params body}
    variable RULES {}  ;# rewrite rules: {pattern template} pairs
    array set OP {}
    array set LOSS {}
    namespace eval g {}       ;# one command for each op: it adds a node
    namespace eval fwd {}     ;# one proc for each op: it works on tensors
    namespace eval layers {}  ;# one command for each layer
    namespace eval lbody {namespace path ::ai::g}
    namespace eval opdef {}
}

# ---- The builder

proc ::ai::Begin {{G {}}} {
    variable B
    array unset B
    set B(nodes) {}
    set B(n) 0
    set B(dtype) f32
    if {$G ne ""} {
        set B(nodes) [dict get $G nodes]
        set B(n) [dict get $G next]
        set B(dtype) [dict get $G dtype]
        foreach node $B(nodes) {set B(known,[lindex $node 0]) 1}
    }
}

# Adds a node and gives its id. A number as an input becomes a const node.
proc ::ai::emit {op ins {attrs {}}} {
    variable B
    set ids {}
    foreach i $ins {
        if {![info exists B(known,$i)]} {
            if {![string is double -strict $i]} {error "graph: \"$i\" is not a node or a number (op $op)"}
            set c n[incr B(n)]
            lappend B(nodes) [list $c const {} $i]
            set B(known,$c) 1
            set i $c
        }
        lappend ids $i
    }
    set id n[incr B(n)]
    lappend B(nodes) [list $id $op $ids $attrs]
    set B(known,$id) 1
    return $id
}

proc ::ai::Named {kind name} {
    variable B
    if {[info exists B(known,$name)]} {error "graph: the name \"$name\" is in use"}
    lappend B(nodes) [list $name $kind {} {}]
    set B(known,$name) 1
    return $name
}

# ---- op NAME {inputs} { forward {script}; grad INPUT {script}; is {script} }
#
# forward: a script on tensors, with one variable for each input and `args`
#          for the attributes.
# grad:    the gradient for one input, in the graph vocabulary. Variables:
#          each input (a node), `y` (the result node), `g` (the gradient of
#          the result), `attrs`. An input with no grad clause gets no
#          gradient.
# is:      the op is a combination of other ops. It needs no grad clause.

proc ::ai::op {name params body} {
    variable OP
    if {[llength [info commands ::$name]] && ![info exists OP($name)]} {
        error "op: \"$name\" is a Tcl command; use another name"
    }
    set ::ai::opdef::def [dict create params $params grads {}]
    namespace eval ::ai::opdef $body
    set def $::ai::opdef::def
    if {[dict exists $def is]} {
        proc ::ai::g::$name $params [dict get $def is]
    } else {
        if {![dict exists $def forward]} {error "op $name: the body needs a forward or an is clause"}
        proc ::ai::fwd::$name [concat $params args] [dict get $def forward]
        proc ::ai::g::$name [concat $params args] "::ai::emit $name \[list [join [lmap p $params {string cat \$ $p}] { }]\] \$args"
    }
    set OP($name) $def
    return $name
}
proc ::ai::opdef::forward {script} {variable def; dict set def forward $script}
proc ::ai::opdef::is {script} {variable def; dict set def is $script}
proc ::ai::opdef::grad {input script} {
    variable def
    if {$input ni [dict get $def params]} {error "op: grad names \"$input\", and the inputs are [dict get $def params]"}
    dict set def grads $input $script
}

# ---- rewrite PATTERN TEMPLATE
# A pattern is {op ARG ...}. An ARG in capitals is a variable, and a list is
# a pattern for the node of that input.

proc ::ai::rewrite {pattern template} {
    variable RULES
    lappend RULES [list $pattern $template]
    return
}

proc ::ai::Match {pat id nodeVar bindVar} {
    upvar 1 $nodeVar N $bindVar bind
    if {[llength $pat] == 1 && [string is upper -strict [string index $pat 0]]} {
        if {[info exists bind($pat)]} {return [expr {$bind($pat) eq $id}]}
        set bind($pat) $id
        return 1
    }
    if {![info exists N($id)]} {return 0}
    lassign $N($id) _ op ins
    if {$op ne [lindex $pat 0] || [llength $ins] != [llength $pat] - 1} {return 0}
    foreach i $ins p [lrange $pat 1 end] {
        if {![Match $p $i N bind]} {return 0}
    }
    return 1
}

proc ::ai::Build {tmpl outVar nodeVar bindVar counterVar} {
    upvar 1 $outVar out $nodeVar N $bindVar bind $counterVar n
    set ins {}
    foreach p [lrange $tmpl 1 end] {
        if {[info exists bind($p)]} {
            lappend ins $bind($p)
        } else {
            lassign [Build $p out N bind n] op sub
            set id n[incr n]
            set N($id) [list $id $op $sub {}]
            lappend out $N($id)
            lappend ins $id
        }
    }
    list [lindex $tmpl 0] $ins
}

# Applies the rewrite rules and removes the nodes that no result uses.
proc ::ai::simplify {G} {
    variable RULES
    set n [dict get $G next]
    set out {}
    foreach node [dict get $G nodes] {
        lassign $node id op ins attrs
        set N($id) $node
        foreach rule $RULES {
            lassign $rule pat tmpl
            array unset bind
            if {[Match $pat $id N bind]} {
                lassign [Build $tmpl out N bind n] op ins
                set node [list $id $op $ins {}]
                set N($id) $node
                break
            }
        }
        lappend out $node
    }
    foreach id [dict get $G out] {set live($id) 1}
    set kept {}
    foreach node [lreverse $out] {
        lassign $node id op ins
        if {![info exists live($id)]} continue
        foreach i $ins {set live($i) 1}
        lappend kept $node
    }
    dict set G nodes [lreverse $kept]
    dict set G next $n
    Finish $G
}

# ---- Code generation and the `ztcl` program

# The Tcl script of a graph: one command for each node.
proc ::ai::Script {G} {
    set dt [dict get $G dtype]
    set lines {}
    foreach node [dict get $G nodes] {
        lassign $node id op ins attrs
        switch -- $op {
            input - param {}
            const {lappend lines "set $id \[tensor scalar $attrs $dt\]"}
            default {
                set words [lmap i $ins {string cat \$\{ $i \}}]
                lappend lines [string trimright "set $id \[::ai::fwd::$op [join $words { }] $attrs"]\]
            }
        }
    }
    lappend lines "list [join [lmap i [dict get $G out] {string cat \$\{ $i \}}] { }]"
    join $lines \n
}

proc ::ai::Finish {G} {
    dict set G code [list {__e} "dict with __e {}\n[Script $G]"]
    return $G
}

# Runs a graph. ENV is a dict of input names and tensors. The result is a
# dict of result names and tensors.
proc ::ai::run {G env} {
    set vals [apply [dict get $G code] [dict merge [dict get $G params] $env]]
    set res {}
    foreach name [dict get $G names] v $vals {dict set res $name $v}
    return $res
}

# The first result of a net for the input X.
proc ::ai::forward {G x} {
    lindex [apply [dict get $G code] [dict replace [dict get $G params] x $x]] 0
}

# graph print G: one line for each node. graph script G: the Tcl code.
# graph inputs G: the names of the inputs.
proc ::ai::graph {cmd G} {
    switch -- $cmd {
        print {
            set lines {}
            foreach node [dict get $G nodes] {
                lassign $node id op ins attrs
                if {$op eq "param"} {
                    lappend lines [format "%-12s = param {%s}" $id [tensor shape [dict get $G params $id]]]
                } else {
                    lappend lines [string trimright [format "%-12s = %s %s %s" $id $op $ins $attrs]]
                }
            }
            lappend lines "results: [dict get $G names] = [dict get $G out]"
            join $lines \n
        }
        script {Script $G}
        inputs {lmap node [dict get $G nodes] {if {[lindex $node 1] ne "input"} continue; lindex $node 0}}
        default {error "graph: unknown subcommand \"$cmd\": use print, script, or inputs"}
    }
}

# ---- layer NAME {arguments} BODY
#
# The body runs in the graph vocabulary. Variables: `x` (the node that
# comes in), `in` (its feature count), and the arguments. `param NAME SHAPE
# ?-init SPEC?` makes a parameter and gives its node. `features N` sets the
# feature count that goes out. The result of the body is the node that goes
# out.

proc ::ai::layer {name params body} {
    proc ::ai::layers::$name $params [format {
        variable ::ai::L
        set L(layer) %1$s[incr L(count,%1$s)]
        set L(x) [apply [list {x in %2$s} %3$s ::ai::lbody] $L(x) $L(features) %4$s]
        return
    } $name $params [list $body] [join [lmap p $params {string cat \$ [lindex $p 0]}] { }]]
    return $name
}

proc ::ai::lbody::features {n} {set ::ai::L(features) $n}

# Init specs: zeros, ones, {uniform A} (from -A to A), {normal STD}, and
# xavier (uniform, A = sqrt(6 / (rows + columns))).
proc ::ai::lbody::param {name shape args} {
    variable ::ai::L
    variable ::ai::B
    set init xavier
    foreach {o v} $args {
        if {$o ne "-init"} {error "param: unknown option \"$o\""}
        set init $v
    }
    set full $L(layer).$name
    set seed [expr {$L(seed) * 1000003 + [incr L(nparam)]}]
    set dt $B(dtype)
    switch -- [lindex $init 0] {
        zeros {set t [tensor zeros $shape $dt]}
        ones {set t [tensor ones $shape $dt]}
        uniform {set a [lindex $init 1]; set t [tensor rand $shape -seed $seed -dtype $dt -lo [expr {-$a}] -hi $a]}
        normal {set t [tensor randn $shape -seed $seed -dtype $dt -std [lindex $init 1]]}
        xavier {
            set a [expr {sqrt(6.0 / ([lindex $shape 0] + [lindex $shape end]))}]
            set t [tensor rand $shape -seed $seed -dtype $dt -lo [expr {-$a}] -hi $a]
        }
        default {error "param: unknown init \"$init\""}
    }
    dict set L(params) $full $t
    ::ai::Named param $full
}

# An op with one input is a layer with no parameters: relu, tanh, softmax.
proc ::ai::layers::Unknown {name args} {
    variable ::ai::L
    variable ::ai::OP
    if {![info exists OP($name)] || [llength [dict get $OP($name) params]] != 1} {
        error "net: \"$name\" is not a layer and not an op with one input"
    }
    set L(x) [::ai::g::$name $L(x) {*}$args]
    return
}
namespace eval ::ai::layers {namespace unknown ::ai::layers::Unknown}

# net NAME ?-dtype DT? ?-seed N? BODY
# The body has one layer command for each line. The result is a graph with
# the input `x` and one result.
proc ::ai::net {name args} {
    variable B
    variable L
    set body [lindex $args end]
    array unset L
    array set L {x {} features {} params {} seed 0 nparam 0}
    Begin
    foreach {o v} [lrange $args 0 end-1] {
        switch -- $o {
            -dtype {set B(dtype) $v}
            -seed {set L(seed) $v}
            default {error "net: unknown option \"$o\""}
        }
    }
    namespace eval ::ai::layers $body
    if {$L(x) eq ""} {error "net $name: the body has no input layer"}
    Finish [dict create name $name nodes $B(nodes) next $B(n) dtype $B(dtype) \
        out [list $L(x)] names out params $L(params) features $L(features)]
}

proc ::ai::layers::input {n} {
    variable ::ai::L
    set L(features) $n
    set L(x) [::ai::Named input x]
    return
}

# The count of parameter elements of a graph.
proc ::ai::nparams {G} {
    set n 0
    dict for {name t} [dict get $G params] {incr n [tensor size $t]}
    return $n
}

# ---- loss NAME {out input ...} BODY, and objective NET LOSS
#
# The body is an expression in the graph vocabulary with a scalar result.
# `out` is the result of the net. Each other name is a new input.

proc ::ai::loss {name params body} {
    variable LOSS
    set LOSS($name) [list $params $body]
    return $name
}

# The graph of a net with a loss: the inputs are x and the inputs of the
# loss, and the result is the scalar `loss`.
proc ::ai::objective {G lossName} {
    variable LOSS
    variable B
    if {![info exists LOSS($lossName)]} {error "objective: unknown loss \"$lossName\""}
    lassign $LOSS($lossName) params body
    Begin $G
    set vals [list [lindex [dict get $G out] 0]]
    foreach p [lrange $params 1 end] {lappend vals [Named input $p]}
    set out [apply [list $params $body ::ai::g] {*}$vals]
    dict set G nodes $B(nodes)
    dict set G next $B(n)
    dict set G out [list $out]
    dict set G names loss
    simplify $G
}

# ---- grad G ?-wrt NAMES?
#
# Gives a graph with the results `loss` and one gradient for each name of
# NAMES (default: each parameter). The first result of G must be a scalar.

proc ::ai::grad {G args} {
    variable B
    variable OP
    set wrt [dict keys [dict get $G params]]
    foreach {o v} $args {
        if {$o ne "-wrt"} {error "grad: unknown option \"$o\""}
        set wrt $v
    }
    # A node needs a gradient when a name of -wrt is below it.
    foreach w $wrt {set need($w) 1}
    set nodes [dict get $G nodes]
    foreach node $nodes {
        lassign $node id op ins
        foreach i $ins {
            if {[info exists need($i)]} {set need($id) 1; break}
        }
    }
    Begin $G
    set top [lindex [dict get $G out] 0]
    set adj($top) [emit const {} 1.0]
    foreach node [lreverse $nodes] {
        lassign $node id op ins attrs
        if {![info exists adj($id)] || $op in {input param const}} continue
        set def $OP($op)
        set params [dict get $def params]
        foreach i $ins p $params {
            if {![info exists need($i)] || ![dict exists $def grads $p]} continue
            set c [apply [list [concat $params y g attrs] [dict get $def grads $p] ::ai::g] {*}$ins $id $adj($id) $attrs]
            if {[info exists adj($i)]} {set adj($i) [emit add [list $adj($i) $c]]} else {set adj($i) $c}
        }
    }
    set out [list $top]
    foreach w $wrt {
        if {![info exists adj($w)]} {set adj($w) [emit zeroslike [list $w]]}
        lappend out $adj($w)
    }
    dict set G nodes $B(nodes)
    dict set G next $B(n)
    dict set G out $out
    dict set G names [concat loss $wrt]
    simplify $G
}

# gradcheck OBJECTIVE ENV ?-eps E? ?-samples N? ?-seed S?
# Compares the gradients of `grad` with central finite differences on
# N random elements of each parameter. Gives the largest relative error.
# Use an f64 net.
proc ::ai::gradcheck {G env args} {
    array set o {-eps 1e-6 -samples 6 -seed 1}
    array set o $args
    set gg [grad $G]
    set an [run $gg $env]
    set worst 0.0
    set k 0
    dict for {name t} [dict get $G params] {
        set flat [tensor flat $t]
        set ga [tensor flat [dict get $an $name]]
        set n [llength $flat]
        set picks [tensor flat [tensor rand $o(-samples) -seed [expr {$o(-seed) + [incr k]}] -dtype i32 -lo 0 -hi $n]]
        foreach i $picks {
            set v [lindex $flat $i]
            set f {}
            foreach d [list $o(-eps) [expr {-$o(-eps)}]] {
                set G2 $G
                dict set G2 params $name [tensor of [lreplace $flat $i $i [expr {$v + $d}]] -dtype [tensor dtype $t] -shape [tensor shape $t]]
                lappend f [tensor item [dict get [run $G2 $env] loss]]
            }
            set num [expr {([lindex $f 0] - [lindex $f 1]) / (2 * $o(-eps))}]
            set a [lindex $ga $i]
            set err [expr {abs($a - $num) / max(1e-8, abs($a) + abs($num))}]
            if {$err > $worst} {set worst $err}
        }
    }
    return $worst
}

# ---- The base vocabulary

namespace eval ::ai {
    op add {a b} { forward {tensor add $a $b}; grad a {sumto $g $a}; grad b {sumto $g $b} }
    op sub {a b} { forward {tensor sub $a $b}; grad a {sumto $g $a}; grad b {sumto [neg $g] $b} }
    op mul {a b} { forward {tensor mul $a $b}; grad a {sumto [mul $g $b] $a}; grad b {sumto [mul $g $a] $b} }
    op div {a b} { forward {tensor div $a $b}; grad a {sumto [div $g $b] $a}; grad b {sumto [neg [div [mul $g $y] $b]] $b} }
    op neg {x} { forward {tensor neg $x}; grad x {neg $g} }
    op exp {x} { forward {tensor exp $x}; grad x {mul $g $y} }
    op log {x} { forward {tensor log $x}; grad x {div $g $x} }
    op sqrt {x} { forward {tensor sqrt $x}; grad x {div $g [mul 2 $y]} }
    op square {x} { forward {tensor square $x}; grad x {mul $g [mul 2 $x]} }
    op tanh {x} { forward {tensor tanh $x}; grad x {mul $g [sub 1 [square $y]]} }
    op sigmoid {x} { forward {tensor sigmoid $x}; grad x {mul $g [mul $y [sub 1 $y]]} }
    op relu {x} { forward {tensor relu $x}; grad x {mul $g [step $x]} }
    op abs {x} { forward {tensor abs $x}; grad x {mul $g [sign $x]} }
    op sin {x} { forward {tensor sin $x}; grad x {mul $g [cos $x]} }
    op cos {x} { forward {tensor cos $x}; grad x {neg [mul $g [sin $x]]} }
    op step {x} { forward {tensor step $x} }
    op sign {x} { forward {tensor sign $x} }
    op zeroslike {x} { forward {tensor zeros [tensor shape $x] [tensor dtype $x]} }
    op matmul {a b} {
        forward {tensor matmul $a $b}
        grad a {matmul $g [transpose $b]}
        grad b {matmul [transpose $a] $g}
    }
    op transpose {x} { forward {tensor transpose $x}; grad x {transpose $g} }
    # sumto and expand use the shape of `like`. Each is the adjoint of the other.
    op sumto {x like} { forward {tensor sumto $x [tensor shape $like]}; grad x {expand $g $x} }
    op expand {x like} { forward {tensor expand $x [tensor shape $like]}; grad x {sumto $g $x} }
    op sum {x} { forward {tensor sum $x}; grad x {expand $g $x} }
    op divn {x like} { forward {tensor div $x [tensor size $like]}; grad x {divn $g $like} }
    op mean {x} { is {divn [sum $x] $x} }
    op rowsum {x} { forward {tensor sum $x -axis -1 -keepdims}; grad x {expand $g $x} }
    op softmax {x} { forward {tensor softmax $x}; grad x {mul $y [sub $g [rowsum [mul $g $y]]]} }
    op logsoftmax {x} { forward {tensor logsoftmax $x}; grad x {sub $g [mul [exp $y] [rowsum $g]]} }
    op pick {x idx} { forward {tensor pick $x $idx}; grad x {unpick $g $idx $x} }
    op unpick {v idx like} { forward {tensor unpick $v $idx [tensor shape $like]}; grad v {pick $g $idx} }

    layer linear {n} {
        set W [param W [list $in $n]]
        set b [param b $n -init zeros]
        features $n
        add [matmul $x $W] $b
    }

    # The cross entropy for class numbers `y` (i32), and the mean squared error.
    loss xent {out y} { neg [mean [pick [log $out] $y]] }
    loss mse {out y} { mean [square [sub $out $y]] }

    # log(softmax(x)) loses precision and gives -Inf for a small probability.
    rewrite {log {softmax X}} {logsoftmax X}

    namespace export op layer net loss objective grad gradcheck rewrite simplify run forward graph nparams emit
}
namespace import ::ai::*
