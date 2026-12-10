# ztcl::train: a decoder-only transformer (GPT style), its byte-level
# BPE tokenizer, and its trainer, in Tcl on the commands of
# ztcl::tensor (docs/modules/train.md).
#
# - bpe learn splits the text into words (a run of letters or digits, or
#   a run of other marks, each with its space before it), counts each
#   word once, and merges the most frequent pair of tokens in the words
#   again and again. A tie goes to the pair with the lower ids. Ids 0 to
#   255 are the bytes of UTF-8, and merge i makes the id 256 + i.
# - A model is a dict: its config and its params. Each layer has a
#   layernorm, one `causal` for each head with its own Q, K, V, and
#   output matrices, a layernorm, and an MLP of 4 d with gelu. The
#   output uses the token embedding again (tied weights).
# - trainer step adds the gradients of each sequence of the batch (one
#   tape for each sequence), clips their global norm, and does one step
#   of AdamW with the learning rate of a warmup and a cosine schedule.
#   Biases and the gains of the layernorms get no weight decay. With a
#   teacher, the loss mixes the cross-entropy of the labels with the
#   cross-entropy of the softmax of the teacher at a temperature
#   (distillation).
# - quant gives the int8 form of a matrix: a scale for each row (the
#   largest magnitude over 127) and each element rounded to the nearest
#   integer of x / scale, for `ztcl::tensor dequant`.
# - The device of a model is the device of its params: `to auto` puts
#   them on the GPU when the capability gpu is on and a GPU is usable.
#   Each command runs on the device of the params.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tensor

namespace eval ::ztcl::train {
    namespace export bpe model trainer checkpoint sample quant
    namespace path ::ztcl::tensor
}

proc ::ztcl::train::Err {msg} {
    return -code error -level 2 -errorcode {ZTCL TRAIN} $msg
}

# Checks that M is a model, or with TRAINER a trainer.
proc ::ztcl::train::Is {x kind who} {
    set keys [expr {$kind eq "model" ? {config params} : {model opts step state}}]
    if {[catch {dict size $x} n] || $n != [llength $keys]} {
        return -code error -level 2 -errorcode {ZTCL TRAIN} "train $who: the value is not a $kind"
    }
    foreach k $keys {
        if {![dict exists $x $k]} { return -code error -level 2 -errorcode {ZTCL TRAIN} "train $who: the value is not a $kind" }
    }
}

# Parses the options ARGS into the dict DEFAULTS. Each value must be a
# number unless its key is in TEXT.
proc ::ztcl::train::Opts {who defaults argv {text {}}} {
    if {[llength $argv] % 2} {
        return -code error -level 2 -errorcode {ZTCL TRAIN} "train $who: the option \"[lindex $argv end]\" has no value"
    }
    foreach {k v} $argv {
        if {![dict exists $defaults $k]} {
            return -code error -level 2 -errorcode {ZTCL TRAIN} "train $who: unknown option \"$k\": must be [join [dict keys $defaults] {, }]"
        }
        if {$k ni $text && ![string is double -strict $v]} {
            return -code error -level 2 -errorcode {ZTCL TRAIN} "train $who: the option $k needs a number, not \"$v\""
        }
        dict set defaults $k $v
    }
    return $defaults
}

# ---- The tokenizer ----

namespace eval ::ztcl::train::bpe {
    namespace export learn encode decode size
    namespace ensemble create
    namespace path {::ztcl::train ::ztcl::tensor}
}

# The words of TEXT, each a list of byte ids.
proc ::ztcl::train::bpe::Words {text} {
    set out {}
    foreach w [regexp -all -inline {\s?[[:alnum:]]+|\s?[^[:alnum:][:space:]]+|\s+} $text] {
        lappend out [Utf8 $w]
    }
    return $out
}

# The bytes of the UTF-8 form of the string S, as integers.
proc ::ztcl::train::bpe::Utf8 {s} {
    set out {}
    foreach ch [split $s {}] {
        set c [scan $ch %c]
        if {$c < 0x80} {
            lappend out $c
        } elseif {$c < 0x800} {
            lappend out [expr {0xC0 | ($c >> 6)}] [expr {0x80 | ($c & 0x3F)}]
        } elseif {$c < 0x10000} {
            lappend out [expr {0xE0 | ($c >> 12)}] [expr {0x80 | (($c >> 6) & 0x3F)}] [expr {0x80 | ($c & 0x3F)}]
        } else {
            lappend out [expr {0xF0 | ($c >> 18)}] [expr {0x80 | (($c >> 12) & 0x3F)}] [expr {0x80 | (($c >> 6) & 0x3F)}] [expr {0x80 | ($c & 0x3F)}]
        }
    }
    return $out
}

# The string of the UTF-8 bytes B (integers). A byte that starts no
# valid sequence gives U+FFFD.
proc ::ztcl::train::bpe::FromUtf8 {b} {
    set s ""
    set n [llength $b]
    for {set i 0} {$i < $n} {incr i} {
        set c [lindex $b $i]
        if {$c < 0x80} { append s [format %c $c]; continue }
        if {$c >= 0xF0 && $c < 0xF8} {
            set k 3; set v [expr {$c & 0x07}]
        } elseif {$c >= 0xE0} {
            set k 2; set v [expr {$c & 0x0F}]
        } elseif {$c >= 0xC0} {
            set k 1; set v [expr {$c & 0x1F}]
        } else {
            append s \uFFFD; continue
        }
        if {$c >= 0xF8 || $i + $k >= $n} { append s \uFFFD; continue }
        set ok 1
        for {set j 1} {$j <= $k} {incr j} {
            set d [lindex $b [expr {$i + $j}]]
            if {($d & 0xC0) != 0x80} { set ok 0; break }
            set v [expr {($v << 6) | ($d & 0x3F)}]
        }
        if {!$ok} { append s \uFFFD; continue }
        append s [format %c $v]
        incr i $k
    }
    return $s
}

# Applies the merge of the pair A B to the id list W.
proc ::ztcl::train::bpe::Merge {w a b id} {
    set out {}
    set n [llength $w]
    for {set i 0} {$i < $n} {incr i} {
        if {$i + 1 < $n && [lindex $w $i] == $a && [lindex $w $i+1] == $b} {
            lappend out $id
            incr i
        } else {
            lappend out [lindex $w $i]
        }
    }
    return $out
}

proc ::ztcl::train::bpe::learn {text args} {
    set o [Opts "bpe learn" {-vocab 512} $args]
    set vocab [dict get $o -vocab]
    if {![string is integer -strict $vocab] || $vocab < 256} { Err "train bpe learn: -vocab needs an integer of 256 or more" }
    set count [dict create]
    foreach w [Words $text] { dict incr count $w }
    set words [dict keys $count]
    set freq [dict values $count]
    set merges {}
    for {set id 256} {$id < $vocab} {incr id} {
        set pairs [dict create]
        foreach w $words f $freq {
            set n [llength $w]
            for {set i 0} {$i + 1 < $n} {incr i} { dict incr pairs [lrange $w $i $i+1] $f }
        }
        set best {}
        set bc 0
        dict for {p c} $pairs {
            if {$c > $bc || ($c == $bc && [Less $p $best])} {
                set best $p
                set bc $c
            }
        }
        if {$bc < 2} break
        lappend merges $best
        lassign $best a b
        set words [lmap w $words { Merge $w $a $b $id }]
    }
    dict create merges $merges
}

# True when the pair P sorts before the pair Q.
proc ::ztcl::train::bpe::Less {p q} {
    lassign $p a b
    lassign $q c d
    expr {$a < $c || ($a == $c && $b < $d)}
}

proc ::ztcl::train::bpe::size {tok} {
    expr {256 + [llength [dict get $tok merges]]}
}

proc ::ztcl::train::bpe::encode {tok text} {
    set ranks [dict create]
    set id 256
    foreach p [dict get $tok merges] { dict set ranks $p $id; incr id }
    set cache [dict create]
    set out {}
    foreach w [Words $text] {
        if {![dict exists $cache $w]} {
            set x $w
            while {[llength $x] > 1} {
                set best {}
                set bid {}
                for {set i 0} {$i + 1 < [llength $x]} {incr i} {
                    set p [lrange $x $i $i+1]
                    if {[dict exists $ranks $p] && ($bid eq "" || [dict get $ranks $p] < $bid)} {
                        set bid [dict get $ranks $p]
                        set best $p
                    }
                }
                if {$bid eq ""} break
                set x [Merge $x {*}$best $bid]
            }
            dict set cache $w $x
        }
        lappend out {*}[dict get $cache $w]
    }
    return $out
}

proc ::ztcl::train::bpe::decode {tok ids} {
    set bytes [dict create]
    for {set i 0} {$i < 256} {incr i} { dict set bytes $i $i }
    set id 256
    foreach p [dict get $tok merges] {
        dict set bytes $id [list {*}[dict get $bytes [lindex $p 0]] {*}[dict get $bytes [lindex $p 1]]]
        incr id
    }
    set out {}
    foreach i $ids {
        if {![dict exists $bytes $i]} { Err "train bpe decode: the id \"$i\" is not in the vocabulary" }
        lappend out {*}[dict get $bytes $i]
    }
    FromUtf8 $out
}

# ---- The model ----

namespace eval ::ztcl::train::model {
    namespace export create loss generate hidden embed size config params device
    namespace ensemble create
    namespace path {::ztcl::train ::ztcl::tensor ::ztcl::tensor::tape}
}

proc ::ztcl::train::model::create {args} {
    set o [Opts "model create" {-vocab 512 -ctx 128 -dim 128 -heads 4 -layers 2 -seed 1 -device auto} $args {-device}]
    set V [dict get $o -vocab]
    set N [dict get $o -ctx]
    set D [dict get $o -dim]
    set H [dict get $o -heads]
    set L [dict get $o -layers]
    foreach x [list $V $N $D $H $L] {
        if {![string is integer -strict $x] || $x < 1} { Err "train model create: -vocab, -ctx, -dim, -heads, and -layers need positive integers" }
    }
    if {$D % $H} { Err "train model create: -dim $D is not a multiple of -heads $H" }
    set dev [dict get $o -device]
    if {$dev ni {cpu gpu auto}} { Err "train model create: -device must be cpu, gpu, or auto" }
    set seed [dict get $o -seed]
    set hs [expr {$D / $H}]
    set std 0.02
    set rstd [expr {0.02 / sqrt(2.0 * $L)}]
    set P [dict create]
    set s [expr {$seed * 1000003}]
    dict set P emb [randn [list $V $D] -seed [incr s] -std $std]
    dict set P pos [randn [list $N $D] -seed [incr s] -std $std]
    for {set l 0} {$l < $L} {incr l} {
        dict set P l$l.g1 [ones [list $D]]
        dict set P l$l.b1 [zeros [list $D]]
        for {set h 0} {$h < $H} {incr h} {
            foreach w {q k v} { dict set P l$l.$w$h [randn [list $D $hs] -seed [incr s] -std $std] }
            dict set P l$l.o$h [randn [list $hs $D] -seed [incr s] -std $rstd]
        }
        dict set P l$l.bo [zeros [list $D]]
        dict set P l$l.g2 [ones [list $D]]
        dict set P l$l.b2 [zeros [list $D]]
        dict set P l$l.w1 [randn [list $D [expr {4 * $D}]] -seed [incr s] -std $std]
        dict set P l$l.c1 [zeros [list [expr {4 * $D}]]]
        dict set P l$l.w2 [randn [list [expr {4 * $D}] $D] -seed [incr s] -std $rstd]
        dict set P l$l.c2 [zeros [list $D]]
    }
    dict set P gf [ones [list $D]]
    dict set P bf [zeros [list $D]]
    set P [dict map {k x} $P { to $dev $x }]
    dict create config [dict create vocab $V ctx $N dim $D heads $H layers $L] params $P
}

proc ::ztcl::train::model::config {m} {
    Is $m model "model config"
    dict get $m config
}
proc ::ztcl::train::model::params {m} {
    Is $m model "model params"
    dict get $m params
}
proc ::ztcl::train::model::device {m} { ::ztcl::tensor::device [dict get $m params emb] }

proc ::ztcl::train::model::size {m} {
    Is $m model "model size"
    set n 0
    dict for {k x} [dict get $m params] { incr n [ztcl::tensor size $x] }
    return $n
}

# The ids of a sequence as an i32 tensor, with a check of the range.
proc ::ztcl::train::Ids {cfg ids who} {
    if {[catch {check $ids} t]} {
        if {[catch {of $ids -dtype i32} t]} { Err "train $who: the sequence is not a list of integers" }
    }
    if {[dtype $t] ne "i32" || [rank $t] != 1} { Err "train $who: the sequence needs a list of integers" }
    set n [ztcl::tensor size $t]
    if {$n < 1 || $n > [dict get $cfg ctx]} { Err "train $who: the sequence has $n tokens, and the context is 1 to [dict get $cfg ctx]" }
    set v [dict get $cfg vocab]
    if {[item [min $t]] < 0 || [item [max $t]] >= $v} { Err "train $who: a token is outside 0..[expr {$v - 1}]" }
    return [to cpu $t]
}

# hidden T P CFG IDS: the node of the hidden states (n by d) after the
# last layernorm, on tape T with the param nodes P.
proc ::ztcl::train::model::hidden {T P cfg ids} {
    set ids [Ids $cfg $ids "model hidden"]
    set n [ztcl::tensor size $ids]
    set H [dict get $cfg heads]
    set h [$T add [$T gather [dict get $P emb] $ids] [$T rows [dict get $P pos] 0 [expr {$n - 1}]]]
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
    $T layernorm $h [dict get $P gf] [dict get $P bf] 1e-5
}

# embed T P CFG IDS ?MASK?: the node of the mean of the hidden states
# (1 by d), or their mean with the weights MASK of the tokens.
proc ::ztcl::train::model::embed {T P cfg ids {mask {}}} {
    set h [hidden $T $P $cfg $ids]
    set n [lindex [shape [$T value $h]] 0]
    if {$mask eq ""} { return [$T mean $h -axis 0 -keepdims] }
    if {[llength $mask] != $n} { Err "train model embed: the mask has [llength $mask] weights, and the sequence $n tokens" }
    set s 0.0
    foreach x $mask { set s [expr {$s + $x}] }
    if {$s <= 0} { Err "train model embed: the mask has no weight" }
    set dt [dtype [$T value $h]]
    set w [on [$T value $h] [reshape [of [lmap x $mask { expr {$x / $s} }] -dtype $dt] [list $n 1]]]
    $T sum [$T mul $h [$T const $w]] -axis 0 -keepdims
}

# The node of the logits (n by vocab) of IDS.
proc ::ztcl::train::Logits {T P cfg ids} {
    $T linear [model hidden $T $P $cfg $ids] [dict get $P emb]
}

# The node of the language-model loss of SEQ (n + 1 tokens): the mean
# cross-entropy of each next token, or the mean with the weights MASK
# of the n targets.
proc ::ztcl::train::LmLoss {T P cfg seq {mask {}} {who "trainer step"}} {
    set seq [Ids [dict replace $cfg ctx [expr {[dict get $cfg ctx] + 1}]] $seq $who]
    set n [expr {[ztcl::tensor size $seq] - 1}]
    if {$n < 1} { Err "train: a sequence needs 2 tokens or more" }
    set z [Logits $T $P $cfg [rows $seq 0 [expr {$n - 1}]]]
    set y [rows $seq 1 $n]
    if {$mask eq ""} { return [$T xent $z $y] }
    if {[llength $mask] != $n} { Err "train: the mask has [llength $mask] weights, and the sequence $n targets" }
    $T xent $z $y -weights $mask
}

proc ::ztcl::train::model::loss {m batch args} {
    Is $m model "model loss"
    set o [Opts "model loss" {-masks {}} $args {-masks}]
    set masks [dict get $o -masks]
    set cfg [dict get $m config]
    set s 0.0
    set i 0
    foreach seq $batch {
        set T [tape]
        set P [dict map {k x} [dict get $m params] { $T const $x }]
        set s [expr {$s + [item [$T value [LmLoss $T $P $cfg $seq [lindex $masks $i] "model loss"]]]}]
        $T destroy
        incr i
    }
    if {$i == 0} { Err "train model loss: the batch is empty" }
    expr {$s / $i}
}

proc ::ztcl::train::model::generate {m ids count args} {
    Is $m model "model generate"
    set o [Opts "model generate" {-temp 1.0 -seed 1 -topk 0} $args]
    set cfg [dict get $m config]
    set N [dict get $cfg ctx]
    set temp [dict get $o -temp]
    set out $ids
    for {set i 0} {$i < $count} {incr i} {
        set ctx [lrange $out end-[expr {$N - 1}] end]
        set T [tape]
        set P [dict map {k x} [dict get $m params] { $T const $x }]
        set z [$T value [Logits $T $P $cfg $ctx]]
        $T destroy
        set last [expr {[lindex [shape $z] 0] - 1}]
        set z [to cpu [rows $z $last $last]]
        set z [reshape $z [list [lindex [shape $z] 1]]]
        if {$temp <= 0} {
            set next [item [argmax $z]]
        } else {
            set k [dict get $o -topk]
            set p [softmax [reshape [div [cast $z f64] $temp] [list 1 [ztcl::tensor size $z]]]]
            set p [flat $p]
            if {$k > 0} {
                set cut [lindex [lsort -real -decreasing $p] [expr {min($k, [llength $p]) - 1}]]
                set p [lmap x $p { expr {$x >= $cut ? $x : 0.0} }]
            }
            set tot 0.0
            foreach x $p { set tot [expr {$tot + $x}] }
            set r [expr {[item [rand {1} -seed [expr {[dict get $o -seed] * 7919 + $i}] -dtype f64]] * $tot}]
            set next 0
            set acc 0.0
            foreach x $p {
                set acc [expr {$acc + $x}]
                if {$acc > $r} break
                incr next
            }
            if {$next >= [llength $p]} { set next [expr {[llength $p] - 1}] }
        }
        lappend out $next
    }
    return $out
}

# ---- The trainer ----

namespace eval ::ztcl::train::trainer {
    namespace export create step lr model
    namespace ensemble create
    namespace path {::ztcl::train ::ztcl::tensor}
}

proc ::ztcl::train::trainer::create {m args} {
    Is $m model "trainer create"
    set o [Opts "trainer create" {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.1 -beta1 0.9 -beta2 0.95 -eps 1e-8 -precision fp32} $args {-precision}]
    if {[dict get $o -precision] ni {fp32 bf16 fp16}} { Err "train trainer create: -precision must be fp32, bf16, or fp16" }
    dict create model $m opts $o step 0 state {}
}

proc ::ztcl::train::trainer::model {tr} {
    Is $tr trainer "trainer model"
    dict get $tr model
}

# The learning rate of step S (from 1): a line from 0 to -lr over the
# warmup steps, then a cosine from -lr to -minlr at -steps, then -minlr.
proc ::ztcl::train::trainer::lr {tr {s ""}} {
    Is $tr trainer "trainer lr"
    set o [dict get $tr opts]
    if {$s eq ""} { set s [expr {[dict get $tr step] + 1}] }
    set lr [dict get $o -lr]
    set lo [dict get $o -minlr]
    set w [dict get $o -warmup]
    set n [dict get $o -steps]
    if {$s <= $w} { return [expr {$lr * $s / double(max(1, $w))}] }
    if {$s >= $n} { return $lo }
    set p [expr {($s - $w) / double(max(1, $n - $w))}]
    expr {$lo + 0.5 * ($lr - $lo) * (1.0 + cos(acos(-1) * $p))}
}

# step TR BATCH ?-masks MASKS? ?-loss PROC?: one update. Gives {TR LOSS}.
proc ::ztcl::train::trainer::step {tr batch args} {
    Is $tr trainer "trainer step"
    set opt [Opts "trainer step" {-masks {} -loss {} -batchloss {} -teacher {} -alpha 0.5 -tau 2.0} $args {-masks -loss -batchloss -teacher}]
    set o [dict get $tr opts]
    set m [dict get $tr model]
    set cfg [dict get $m config]
    set params [dict get $m params]
    if {[llength $batch] == 0} { Err "train trainer step: the batch is empty" }
    set gpu [expr {[device [dict get $params emb]] eq "gpu"}]
    if {$gpu} { ztcl::tensor gpu configure -matmul [dict get $o -precision] }
    set grads {}
    set total 0.0
    set losses {}
    set i 0
    set fn [dict get $opt -loss]
    set bfn [dict get $opt -batchloss]
    set teacher [dict get $opt -teacher]
    set units [expr {$bfn eq "" ? $batch : [list $batch]}]
    foreach seq $units {
        set T [tape]
        set P [$T params $params]
        if {$bfn ne ""} {
            set loss [{*}$bfn $T $P $cfg $seq]
        } elseif {$fn ne ""} {
            set loss [{*}$fn $T $P $cfg $seq]
        } elseif {$teacher ne ""} {
            set loss [Distill $T $P $cfg $seq $teacher [dict get $opt -alpha] [dict get $opt -tau]]
        } else {
            set loss [LmLoss $T $P $cfg $seq [lindex [dict get $opt -masks] $i]]
        }
        $T backward $loss
        # The losses come to the host after the loop, in one read.
        lappend losses [reshape [$T value $loss] {1}]
        set g [$T grads $P]
        if {$i == 0} {
            set grads $g
        } else {
            dict for {k x} $g { dict set grads $k [add [dict get $grads $k] $x] }
        }
        $T destroy
        incr i
    }
    if {$gpu} { ztcl::tensor gpu configure -matmul fp32 }
    set grads [dict map {k x} $grads { div $x $i }]
    lassign [clip $grads [dict get $o -clip]] grads norm
    set s [expr {[dict get $tr step] + 1}]
    set lr [lr $tr $s]
    set st [dict get $tr state]
    set out [dict create]
    dict for {k p} $params {
        if {![dict exists $grads $k]} { dict set out $k $p; continue }
        if {[dict exists $st $k]} {
            lassign [dict get $st $k] mm vv
        } else {
            set mm [to [device $p] [zeros [shape $p] [dtype $p]]]
            set vv $mm
        }
        set wd [expr {[rank $p] >= 2 ? [dict get $o -decay] : 0.0}]
        lassign [adam $p [dict get $grads $k] $mm $vv $s -lr $lr -beta1 [dict get $o -beta1] -beta2 [dict get $o -beta2] -eps [dict get $o -eps] -decay $wd] p mm vv
        dict set st $k [list $mm $vv]
        dict set out $k $p
    }
    dict set m params $out
    dict set tr model $m
    dict set tr step $s
    dict set tr state $st
    foreach x [flat [concat {*}$losses]] { set total [expr {$total + $x}] }
    list $tr [expr {$total / $i}]
}

# The node of the loss of distillation on SEQ: ALPHA times the loss of
# the labels plus (1 - ALPHA) TAU^2 times the cross-entropy of the
# softmax of the logits of the teacher over TAU with the log of the
# softmax of the logits of the student over TAU, as a mean over the rows.
proc ::ztcl::train::Distill {T P cfg seq teacher alpha tau} {
    set tcfg [dict get $teacher config]
    if {[dict get $tcfg vocab] != [dict get $cfg vocab]} { Err "train trainer step: the teacher has the vocabulary [dict get $tcfg vocab], and the model [dict get $cfg vocab]" }
    set ids [Ids [dict replace $cfg ctx [expr {[dict get $cfg ctx] + 1}]] $seq "trainer step"]
    set n [expr {[ztcl::tensor size $ids] - 1}]
    set x [rows $ids 0 [expr {$n - 1}]]
    set U [tape]
    set Q [dict map {k v} [dict get $teacher params] { $U const $v }]
    set zt [$U value [Logits $U $Q $tcfg $x]]
    $U destroy
    set zt [::ztcl::tensor::tape::on [$T value [dict get $P emb]] $zt]
    set pt [softmax [div $zt $tau]]
    set z [Logits $T $P $cfg $x]
    set hard [$T xent $z [rows $ids 1 $n]]
    set ls [$T logsoftmax [$T mul $z [$T const [expr {1.0 / $tau}]]]]
    set soft [$T mul [$T sum [$T mul $ls [$T const $pt]]] [$T const [expr {-1.0 * $tau * $tau / $n}]]]
    $T add [$T mul $hard [$T const $alpha]] [$T mul $soft [$T const [expr {1.0 - $alpha}]]]
}

# quant X: the int8 form of the matrix X (rows by cols): a list of the
# bytes (one signed byte for each element, row by row) and the f32
# scales (one for each row), so `dequant BYTES SHAPE SCALES` gives X
# back within half a scale for each element.
proc ::ztcl::train::quant {x} {
    set x [cast [to cpu $x] f64]
    if {[rank $x] != 2} { Err "train quant: the tensor needs rank 2" }
    set s [div [max [abs $x] -axis 1 -keepdims] 127.0]
    set s [add $s [mul [eq $s 0.0] 1.0]]
    set q [div $x $s]
    set q [cast [add $q [mul [sign $q] 0.5]] i32]
    set q [minimum [maximum $q -127] 127]
    list [binary format c* [flat $q]] [cast [reshape $s [list [lindex [shape $x] 0]]] f32]
}

# ---- Checkpoints and samples ----

namespace eval ::ztcl::train::checkpoint {
    namespace export save load
    namespace ensemble create
    namespace path {::ztcl::train ::ztcl::tensor}
}

# save TR: a dict of the config, the step, the options, and the bytes
# of each tensor (params and moments), for a file in binary mode.
proc ::ztcl::train::checkpoint::save {tr} {
    Is $tr trainer "checkpoint save"
    set T [dict create]
    set m [dict get $tr model]
    dict for {k x} [dict get $m params] { dict set T p.$k [Pack $x] }
    dict for {k mv} [dict get $tr state] {
        dict set T m.$k [Pack [lindex $mv 0]]
        dict set T v.$k [Pack [lindex $mv 1]]
    }
    dict create format ztcl-train-1 config [dict get $m config] opts [dict get $tr opts] step [dict get $tr step] tensors $T
}

proc ::ztcl::train::checkpoint::Pack {x} {
    list [dtype $x] [shape $x] [bytes $x]
}

proc ::ztcl::train::checkpoint::Unpack {p dev} {
    lassign $p dt sh b
    to $dev [raw $dt $sh $b]
}

# load DATA ?-device D?: the trainer of a checkpoint.
proc ::ztcl::train::checkpoint::load {data args} {
    set o [Opts "checkpoint load" {-device auto} $args {-device}]
    if {[catch {dict get $data format} f] || $f ne "ztcl-train-1"} { Err "train checkpoint load: the data is not a checkpoint of ztcl::train" }
    set dev [dict get $o -device]
    set P [dict create]
    set st [dict create]
    dict for {k p} [dict get $data tensors] {
        set name [string range $k 2 end]
        switch -- [string index $k 0] {
            p { dict set P $name [Unpack $p $dev] }
            m { dict set st $name [list [Unpack $p $dev] [Unpack [dict get $data tensors v.$name] $dev]] }
        }
    }
    set m [dict create config [dict get $data config] params $P]
    dict create model $m opts [dict get $data opts] step [dict get $data step] state $st
}

# sample TOKENS N COUNT SEED: COUNT windows of N + 1 tokens from the
# list or i32 tensor TOKENS, at offsets from the seed.
proc ::ztcl::train::sample {tokens n count seed} {
    if {[catch {check $tokens} t]} { set t [of $tokens -dtype i32] }
    set len [ztcl::tensor size $t]
    if {$len < $n + 1} { Err "train sample: the tokens have $len ids, and a window needs [expr {$n + 1}]" }
    set at [flat [cast [mul [rand [list $count] -seed $seed -dtype f64] [expr {$len - $n}]] i32]]
    lmap a $at { rows $t $a [expr {$a + $n}] }
}
