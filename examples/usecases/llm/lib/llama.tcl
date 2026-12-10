# The Llama 2 transformer of llama2.c on ztcl::tensor: the forward pass of
# one token with a key-value cache, and generation with sampling.
#
# The forward pass of the token at position pos, for each layer:
# 1. xb = rmsnorm(x) * w_att. rmsnorm divides by sqrt(mean(x^2) + 1e-5).
# 2. One matmul with the joined matrix [wq wk wv] gives q, k, and v.
# 3. RoPE turns each pair (2i, 2i+1) of each head of q and k by the angle
#    pos / 10000^(2i/head_size). The tables C and S of the load have the
#    cosine and the signed sine for each position. The pair swap is one
#    gather with the index list 1 0 3 2 ..., and then
#    rope(x) = x * C + swap(x) * S.
# 4. k and v go at the end of the cache of the layer (one concat each).
# 5. All heads at once: the cache K {T dim} has the shape {T H hs}, and
#    q {H hs} broadcasts over T. The sum over hs gives the scores {T H}.
#    The softmax of each head runs on the transpose {H T}. The weights
#    {T H 1} times V {T H hs}, summed over T, give the output {H hs}.
# 6. x = x + att @ wo.
# 7. xb = rmsnorm(x) * w_ffn. One matmul with [w1 w3] gives a and b, and
#    x = x + (silu(a) * b) @ w2.
# Then the final rmsnorm and the logits x @ wcls.
#
# A matrix of the file is {out in}. The load joins and transposes each
# one to {in out}, because matmul takes the row x {1 in} on the left.
#
# Sampling follows run.c of llama2.c: the xorshift64* generator, the
# temperature, and top-p (nucleus) sampling. So a seed gives the same
# random numbers as llama2.c.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tensor

namespace eval ::llama {
    namespace path ::ztcl::tensor
    variable M64 0xFFFFFFFFFFFFFFFF
}

# llama load CHECKPOINT
# Gives the model: a dict with config, the weights of each layer, the
# RoPE tables, and the swap index.
proc ::llama::load {ck} {
    set c [dict get $ck config]
    set w [dict get $ck weights]
    dict with c {}
    set hs [expr {$dim / $n_heads}]
    set kv [expr {$hs * $n_kv_heads}]
    set m [dict create config $c hs $hs kv $kv]
    dict set m emb [dict get $w tok_embeddings]
    set layers {}
    for {set l 0} {$l < $n_layers} {incr l} {
        set L [dict create]
        dict set L ratt [slice [dict get $w rms_att] $l]
        dict set L rffn [slice [dict get $w rms_ffn] $l]
        dict set L wqkv [transpose [concat [slice [dict get $w wq] $l] [slice [dict get $w wk] $l] [slice [dict get $w wv] $l]]]
        dict set L wo [transpose [slice [dict get $w wo] $l]]
        dict set L w13 [transpose [concat [slice [dict get $w w1] $l] [slice [dict get $w w3] $l]]]
        dict set L w2 [transpose [slice [dict get $w w2] $l]]
        lappend layers $L
    }
    dict set m layers $layers
    dict set m rfinal [dict get $w rms_final]
    if {[dict get $c shared]} {
        dict set m wcls [transpose [dict get $w tok_embeddings]]
    } else {
        dict set m wcls [transpose [dict get $w wcls]]
    }
    # The RoPE tables, as run.c computes them: freq = 1 / 10000^(j/hs) for
    # the even index j of the head, in f32, and the angle pos * freq.
    set cs {}
    set ss {}
    for {set p 0} {$p < $seq_len} {incr p} {
        for {set i 0} {$i < $dim} {incr i 2} {
            set j [expr {$i % $hs}]
            set f [F32 [expr {1.0 / [F32 [expr {pow(10000.0, [F32 [expr {double($j) / $hs}]])}]]}]]
            set a [F32 [expr {$p * $f}]]
            set co [expr {cos($a)}]
            set si [expr {sin($a)}]
            lappend cs $co $co
            lappend ss [expr {-$si}] $si
        }
    }
    dict set m cos [of $cs -shape [list $seq_len $dim]]
    dict set m sin [of $ss -shape [list $seq_len $dim]]
    foreach {key n} [list swapq $dim swapk $kv] {
        set sw {}
        for {set i 0} {$i < $n} {incr i 2} {lappend sw [expr {$i + 1}] $i}
        dict set m $key [of $sw -dtype i32]
    }
    return $m
}

# Rounds a double to the nearest f32.
proc ::llama::F32 {x} {
    binary scan [binary format r $x] r y
    return $y
}

proc ::llama::Rmsnorm {x w} {
    set s [item [mean [square $x]]]
    mul [mul $x [expr {1.0 / sqrt($s + 1e-5)}]] $w
}

proc ::llama::Rope {x cos sin swap n} {
    set xs [reshape [gather [reshape $x [list $n 1]] $swap] [list 1 $n]]
    add [mul $x $cos] [mul $xs $sin]
}

# llama state MODEL
# Gives an empty key-value cache: a list of {K V} for each layer.
proc ::llama::state {m} {
    set kv [dict get $m kv]
    set s {}
    foreach L [dict get $m layers] {lappend s [list [zeros [list 0 $kv]] [zeros [list 0 $kv]]]}
    return $s
}

# llama forward MODEL STATEVAR TOKEN POS
# Runs one token at position POS. It adds the keys and the values of the
# token to the cache in the variable STATEVAR, and gives the logits {1 vocab}.
proc ::llama::forward {m statevar tok pos} {
    upvar 1 $statevar st
    set c [dict get $m config]
    set dim [dict get $c dim]
    set H [dict get $c n_heads]
    set Hk [dict get $c n_kv_heads]
    set hid [dict get $c hidden_dim]
    set hs [dict get $m hs]
    set kvd [dict get $m kv]
    set rep [expr {$H / $Hk}]
    set scale [expr {1.0 / sqrt($hs)}]
    set x [rows [dict get $m emb] $tok $tok]
    set cosq [rows [dict get $m cos] $pos $pos]
    set sinq [rows [dict get $m sin] $pos $pos]
    if {$kvd != $dim} {
        set cosk [slice $cosq * [list 0 [expr {$kvd - 1}]]]
        set sink [slice $sinq * [list 0 [expr {$kvd - 1}]]]
    } else {
        set cosk $cosq
        set sink $sinq
    }
    set T [expr {$pos + 1}]
    set new {}
    set l 0
    foreach L [dict get $m layers] kvc $st {
        lassign $kvc Kc Vc
        set xb [Rmsnorm $x [dict get $L ratt]]
        set qkv [matmul $xb [dict get $L wqkv]]
        set q [slice $qkv * [list 0 [expr {$dim - 1}]]]
        set k [slice $qkv * [list $dim [expr {$dim + $kvd - 1}]]]
        set v [slice $qkv * [list [expr {$dim + $kvd}] [expr {$dim + 2 * $kvd - 1}]]]
        set q [Rope $q $cosq $sinq [dict get $m swapq] $dim]
        set k [Rope $k $cosk $sink [dict get $m swapk] $kvd]
        set Kc [concat $Kc $k]
        set Vc [concat $Vc $v]
        lappend new [list $Kc $Vc]
        if {$rep == 1} {
            set K3 [reshape $Kc [list $T $H $hs]]
            set V3 [reshape $Vc [list $T $H $hs]]
        } else {
            # Grouped heads: repeat each key head rep times.
            set K3 [reshape [expand [reshape $Kc [list $T $Hk 1 $hs]] [list $T $Hk $rep $hs]] [list $T $H $hs]]
            set V3 [reshape [expand [reshape $Vc [list $T $Hk 1 $hs]] [list $T $Hk $rep $hs]] [list $T $H $hs]]
        }
        set sc [mul [sum [mul $K3 [reshape $q [list $H $hs]]] -axis 2] $scale]
        set att [transpose [softmax [transpose $sc]]]
        set o [sum [mul [reshape $att [list $T $H 1]] $V3] -axis 0]
        set x [add $x [matmul [reshape $o [list 1 $dim]] [dict get $L wo]]]
        set xb [Rmsnorm $x [dict get $L rffn]]
        set h [matmul $xb [dict get $L w13]]
        set a [slice $h * [list 0 [expr {$hid - 1}]]]
        set b [slice $h * [list $hid [expr {2 * $hid - 1}]]]
        set g [map {a b} {$a / (1.0 + exp(-$a)) * $b} $a $b]
        set x [add $x [matmul $g [dict get $L w2]]]
        incr l
    }
    set st $new
    set x [Rmsnorm $x [dict get $m rfinal]]
    matmul $x [dict get $m wcls]
}

# ---- Sampling, as in run.c of llama2.c

# llama rng SEED: gives the state of the generator.
proc ::llama::rng {seed} {
    variable M64
    expr {$seed & $M64}
}

# Gives a random u32 and changes the state in the variable VAR.
proc ::llama::U32 {var} {
    variable M64
    upvar 1 $var s
    set s [expr {$s ^ ($s >> 12)}]
    set s [expr {($s ^ ($s << 25)) & $M64}]
    set s [expr {$s ^ ($s >> 27)}]
    expr {(($s * 0x2545F4914F6CDD1D) & $M64) >> 32}
}

# Gives a random f32 in [0, 1), as random_f32 of run.c.
proc ::llama::coin {var} {
    upvar 1 $var s
    expr {([U32 s] >> 8) / 16777216.0}
}

# llama sample LOGITS RNGVAR TEMPERATURE TOPP
# Gives the id of the next token. A temperature of 0 takes the argmax.
proc ::llama::sample {logits rngvar temp topp} {
    upvar 1 $rngvar r
    if {$temp == 0} {return [item [argmax $logits]]}
    set p [softmax [div $logits $temp]]
    set u [coin r]
    if {$topp <= 0 || $topp >= 1} {
        # Multinomial over all tokens, in index order.
        set cdf 0.0
        set i 0
        foreach v [flat $p] {
            set cdf [expr {$cdf + $v}]
            if {$u < $cdf} {return $i}
            incr i
        }
        return [expr {$i - 1}]
    }
    # Top-p: drop the tokens below (1 - topp) / (n - 1), sort the rest by
    # falling probability, and keep the shortest head whose sum is above
    # topp. Then pick in the head with u times its sum.
    set n [size $p]
    set cut [expr {(1.0 - $topp) / ($n - 1)}]
    # The module has no sort and no index of the true elements, so the
    # mask goes to a list and lsearch finds the ids (NOTES.md).
    set ids [lsearch -all -exact -integer [flat [cast [ge $p $cut] i32]] 1]
    set pv [flat [gather [reshape $p [list $n 1]] $ids]]
    set order [lsort -real -decreasing -indices $pv]
    set cum 0.0
    set last [expr {[llength $order] - 1}]
    set j 0
    foreach k $order {
        set cum [expr {$cum + [lindex $pv $k]}]
        if {$cum > $topp} {set last $j; break}
        incr j
    }
    set r2 [expr {$u * $cum}]
    set cdf 0.0
    for {set j 0} {$j <= $last} {incr j} {
        set k [lindex $order $j]
        set cdf [expr {$cdf + [lindex $pv $k]}]
        if {$r2 < $cdf} {return [lindex $ids $k]}
    }
    lindex $ids [lindex $order $last]
}

namespace eval ::llama {
    namespace export load state forward rng coin sample
    namespace ensemble create
}
