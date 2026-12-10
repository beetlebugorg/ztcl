# The training DSL: datasets, optimizers, train, and accuracy.
#
# `train` is one command with a block. The block has `on step` and
# `on epoch` handlers, and each handler is a script of the caller. The
# command builds the objective and its gradient graph one time, then runs
# the gradient graph for each batch. A run depends only on the net, the
# data, the options, and the seed.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ai {
    variable OPT
    array set OPT {}
    namespace eval opt {}
    namespace eval tbody {}
}

# dataset NAME TENSOR ?NAME TENSOR ...?
# A dataset is a dict of input names and tensors with one row count.
proc ::ai::dataset {args} {
    if {[llength $args] % 2 || ![llength $args]} {error "dataset: use NAME TENSOR pairs"}
    set n [lindex [tensor shape [lindex $args 1]] 0]
    foreach {name t} $args {
        if {[lindex [tensor shape $t] 0] != $n} {error "dataset: \"$name\" has [lindex [tensor shape $t] 0] rows, and the first tensor has $n"}
    }
    return $args
}

proc ::ai::rows {ds} {lindex [tensor shape [lindex $ds 1]] 0}

# optimizer NAME {-option default ...} BODY
# The body gives the new value of one parameter. Variables: `p` (the
# parameter), `g` (its gradient), `s` (a dict that the body can change, kept
# for this parameter between steps), `t` (the step number from 1), and one
# variable for each option.
proc ::ai::optimizer {name options body} {
    variable OPT
    set vars {}
    foreach {o v} $options {lappend vars [string range $o 1 end]}
    proc ::ai::opt::$name [concat p g __s t $vars] "upvar 1 \$__s s\n$body"
    set OPT($name) $options
    return $name
}

proc ::ai::tbody::on {event script} {
    if {$event ni {step epoch}} {error "train: unknown event \"$event\": use step or epoch"}
    lappend ::ai::tbody::handlers($event) $script
    return
}

# train NET -data DS ?-epochs N? ?-batch B? ?-optimizer {NAME -option value ...}?
#       ?-loss NAME? ?-seed S? ?-shuffle BOOL? ?-state VAR? ?BODY?
#
# Gives the net with the trained parameters. BODY has `on step SCRIPT` and
# `on epoch SCRIPT` commands. A handler runs in the scope of the caller with
# these variables: `step`, `epoch`, `loss` (the loss of the batch, or the
# mean loss of the epoch), and `net` (the net with its parameters at this
# time). A `break` in a handler stops the training. With -state, the
# variable VAR of the caller keeps the state of the optimizer and the step
# count between calls.
proc ::ai::train {G args} {
    variable OPT
    array set o {-epochs 1 -batch 32 -optimizer {sgd -lr 0.01} -loss xent -seed 0 -shuffle 1 -state {}}
    set body {}
    if {[llength $args] % 2} {
        set body [lindex $args end]
        set args [lrange $args 0 end-1]
    }
    foreach {k v} $args {
        if {$k ni {-data -epochs -batch -optimizer -loss -seed -shuffle -state}} {error "train: unknown option \"$k\""}
        set o($k) $v
    }
    if {![info exists o(-data)]} {error "train: the command needs -data"}
    array unset ::ai::tbody::handlers
    array set ::ai::tbody::handlers {step {} epoch {}}
    namespace eval ::ai::tbody $body
    array set h [array get ::ai::tbody::handlers]

    set oname [lindex $o(-optimizer) 0]
    if {![info exists OPT($oname)]} {error "train: unknown optimizer \"$oname\""}
    array set oo $OPT($oname)
    foreach {k v} [lrange $o(-optimizer) 1 end] {
        if {![info exists oo($k)]} {error "train: the optimizer $oname has no option \"$k\""}
        set oo($k) $v
    }
    set ovals {}
    foreach {k v} $OPT($oname) {lappend ovals $oo($k)}

    set gg [grad [objective $G $o(-loss)]]
    set code [dict get $gg code]
    set pnames [lrange [dict get $gg names] 1 end]
    set params [dict get $G params]
    set ds $o(-data)
    set n [rows $ds]
    foreach name [graph inputs $gg] {
        if {![dict exists $ds $name]} {error "train: the data has no \"$name\""}
    }
    foreach p $pnames {set state($p) {}}
    # One list of row byte strings for each input (see tensor rowbytes).
    dict for {name t} $ds {
        set rowsof($name) [tensor rowbytes $t]
        set meta($name) [list [tensor dtype $t] [lrange [tensor shape $t] 1 end]]
    }
    upvar 1 step step epoch epoch loss loss net net
    set step 0
    if {$o(-state) ne ""} {
        upvar 1 $o(-state) saved
        if {[info exists saved]} {
            array set state [dict get $saved opt]
            set step [dict get $saved step]
        }
    }
    set stop 0
    for {set epoch 1} {$epoch <= $o(-epochs) && !$stop} {incr epoch} {
        set order [expr {$o(-shuffle) ? [tensor perm $n [expr {$o(-seed) * 1000003 + $epoch}]] : [tensor arange $n]}]
        set total 0.0
        set batches 0
        for {set b0 0} {$b0 < $n && !$stop} {incr b0 $o(-batch)} {
            set idx [tensor flat [tensor rows $order $b0 [expr {min($b0 + $o(-batch), $n) - 1}]]]
            set env $params
            foreach name [array names rowsof] {
                set rl $rowsof($name)
                dict set env $name [tensor fromrows {*}$meta($name) [lmap i $idx {lindex $rl $i}]]
            }
            set vals [apply $code $env]
            unset env
            set loss [tensor item [lindex $vals 0]]
            incr step
            set i 0
            foreach p $pnames {
                dict set params $p [::ai::opt::$oname [dict get $params $p] [lindex $vals [incr i]] state($p) $step {*}$ovals]
            }
            set total [expr {$total + $loss}]
            incr batches
            if {[llength $h(step)]} {
                dict set G params $params
                set net $G
                foreach script $h(step) {
                    set rc [catch {uplevel 1 $script} msg opts]
                    if {$rc == 3} {set stop 1; break}
                    if {$rc == 1 || $rc == 2} {return -options $opts $msg}
                }
            }
        }
        set loss [expr {$batches ? $total / $batches : 0.0}]
        dict set G params $params
        set net $G
        foreach script $h(epoch) {
            set rc [catch {uplevel 1 $script} msg opts]
            if {$rc == 3} {set stop 1; break}
            if {$rc == 1 || $rc == 2} {return -options $opts $msg}
        }
    }
    if {$o(-state) ne ""} {set saved [dict create opt [array get state] step $step]}
    dict set G params $params
    return $G
}

# The part of the rows of DS where the largest result of the net is the
# class number `y`.
proc ::ai::accuracy {G ds args} {
    array set o {-batch 1000}
    array set o $args
    set n [rows $ds]
    set x [dict get $ds x]
    set y [dict get $ds y]
    set hit 0
    for {set b0 0} {$b0 < $n} {incr b0 $o(-batch)} {
        set b1 [expr {min($b0 + $o(-batch), $n) - 1}]
        set pred [tensor argmax [forward $G [tensor rows $x $b0 $b1]] -axis 1]
        incr hit [expr {int([tensor item [tensor sum [tensor eq $pred [tensor rows $y $b0 $b1]]]])}]
    }
    expr {double($hit) / $n}
}

namespace eval ::ai {
    optimizer sgd {-lr 0.01 -momentum 0.0} {
        if {$momentum != 0} {
            if {[dict exists $s v]} {set g [tensor axpby $momentum [dict get $s v] 1 $g]}
            dict set s v $g
        }
        tensor axpby 1 $p [expr {-$lr}] $g
    }

    # Adam (Kingma and Ba 2015).
    optimizer adam {-lr 0.001 -b1 0.9 -b2 0.999 -eps 1e-8} {
        if {![dict exists $s m]} {
            set s [dict create m [tensor mul $g 0] v [tensor mul $g 0]]
        }
        set m [tensor add [tensor mul [dict get $s m] $b1] [tensor mul $g [expr {1 - $b1}]]]
        set v [tensor add [tensor mul [dict get $s v] $b2] [tensor mul [tensor square $g] [expr {1 - $b2}]]]
        set s [dict create m $m v $v]
        set mh [tensor div $m [expr {1 - $b1 ** $t}]]
        set vh [tensor div $v [expr {1 - $b2 ** $t}]]
        tensor sub $p [tensor mul [tensor div $mh [tensor add [tensor sqrt $vh] $eps]] $lr]
    }

    namespace export dataset optimizer train accuracy rows
}
namespace import ::ai::*
