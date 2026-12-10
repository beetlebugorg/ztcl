# A reader for the checkpoint format of llama2.c (version 0, f32).
#
# The format: a header of 7 little-endian int32 numbers (dim, hidden_dim,
# n_layers, n_heads, n_kv_heads, vocab_size, seq_len), then the f32 weights
# in a fixed order with no gaps. A negative vocab_size means that the file
# has its own output matrix after the other weights. Otherwise the output
# matrix is the token embedding.
#
# The reader trusts no number of the file. It checks each header number
# against a limit, checks that the heads divide the width, and computes
# the byte count of each tensor from the header. The sum of these counts
# must be the size of the file, so no read goes past the end and no byte
# stays unread. Then it reads the tensors in order with one read each.
# The file needs the capabilities file and channels.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tensor

namespace eval ::checkpoint {
    # The upper limits of each header number. They are large enough for
    # a Llama 2 7B model, and small enough that no product overflows.
    variable LIMIT {dim 16384 hidden_dim 65536 n_layers 256 n_heads 256
        n_kv_heads 256 vocab_size 262144 seq_len 1048576}
    variable FIELDS {dim hidden_dim n_layers n_heads n_kv_heads vocab_size seq_len}
}

proc ::checkpoint::Fail {path msg} {
    return -code error -errorcode {LLM CHECKPOINT} "checkpoint: $path: $msg"
}

# checkpoint layout CONFIG
# Gives the list of {name shape} of the tensors of the file, in file order.
proc ::checkpoint::layout {c} {
    dict with c {}
    set hs [expr {$dim / $n_heads}]
    set kv [expr {$hs * $n_kv_heads}]
    set L $n_layers
    set out [list \
        tok_embeddings [list $vocab_size $dim] \
        rms_att [list $L $dim] \
        wq [list $L $dim $dim] \
        wk [list $L $kv $dim] \
        wv [list $L $kv $dim] \
        wo [list $L $dim $dim] \
        rms_ffn [list $L $dim] \
        w1 [list $L $hidden_dim $dim] \
        w2 [list $L $dim $hidden_dim] \
        w3 [list $L $hidden_dim $dim] \
        rms_final [list $dim] \
        freq_real [list $seq_len [expr {$hs / 2}]] \
        freq_imag [list $seq_len [expr {$hs / 2}]]]
    if {!$shared} {lappend out wcls [list $vocab_size $dim]}
    return $out
}

# checkpoint config PATH
# Reads and checks the header. Gives a dict with the 7 numbers, shared
# (1 when the output matrix is the token embedding), and size (the size of
# the file).
proc ::checkpoint::config {path} {
    variable LIMIT
    variable FIELDS
    set size [file size $path]
    if {$size < 28} {Fail $path "the file has $size bytes, and the header needs 28"}
    set f [open $path rb]
    try {
        set head [::read $f 28]
    } finally {
        close $f
    }
    if {[string length $head] != 28} {Fail $path "the header is short"}
    binary scan $head i7 nums
    set c {}
    foreach k $FIELDS v $nums {dict set c $k $v}
    set shared 1
    if {[dict get $c vocab_size] < 0} {
        set shared 0
        dict set c vocab_size [expr {-[dict get $c vocab_size]}]
    }
    dict for {k v} $c {
        if {$v < 1 || $v > [dict get $LIMIT $k]} {Fail $path "the header field $k is $v, and the range is 1 to [dict get $LIMIT $k]"}
    }
    dict with c {}
    if {$dim % $n_heads} {Fail $path "dim $dim is not a multiple of n_heads $n_heads"}
    if {$n_kv_heads > $n_heads || $n_heads % $n_kv_heads} {Fail $path "n_heads $n_heads is not a multiple of n_kv_heads $n_kv_heads"}
    if {($dim / $n_heads) % 2} {Fail $path "the head size [expr {$dim / $n_heads}] is odd, and RoPE needs pairs"}
    dict set c shared $shared
    dict set c size $size
    set need 28
    foreach {name shape} [layout $c] {
        set n 4
        foreach d $shape {set n [expr {$n * $d}]}
        incr need $n
    }
    if {$need != $size} {Fail $path "the header needs $need bytes, and the file has $size"}
    return $c
}

# checkpoint read PATH
# Gives a dict: config (the dict of `checkpoint config`) and weights (a
# dict of each name and its f32 tensor, with the shape of `layout`).
proc ::checkpoint::read {path} {
    set c [config $path]
    set w {}
    set f [open $path rb]
    try {
        seek $f 28
        foreach {name shape} [layout $c] {
            set n 4
            foreach d $shape {set n [expr {$n * $d}]}
            set bytes [::read $f $n]
            if {[string length $bytes] != $n} {Fail $path "the file became shorter after the check"}
            dict set w $name [ztcl::tensor raw f32 $shape $bytes]
            unset bytes
        }
    } finally {
        close $f
    }
    dict create config $c weights $w
}

namespace eval ::checkpoint {
    namespace export config layout read
    namespace ensemble create
}
