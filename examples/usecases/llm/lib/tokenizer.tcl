# The tokenizer of the Llama 2 models of llama2.c: a SentencePiece BPE
# vocabulary with a score for each piece.
#
# The file (tokenizer.bin of llama2.c): one int32 with the longest piece
# length, then for each token an f32 score, an int32 length, and the bytes
# of the piece. Each number is little-endian. The reader checks each
# length against the longest length and against the end of the file.
#
# Encode works on the UTF-8 bytes of the text:
# 1. Start with BOS (id 1) when -bos is on, then the piece " " (the dummy
#    prefix of SentencePiece) when the text is not empty.
# 2. Look up each UTF-8 character as a piece. A character with no piece
#    becomes one token for each byte: the id is the byte value plus 3.
# 3. Find the adjacent pair whose joined text is a piece with the highest
#    score. The first pair wins a tie. Replace the pair with that piece.
#    Do this again until no pair joins to a piece.
#
# Decode gives the bytes of a piece. After BOS, a leading space goes away.
# A piece of the form <0xHH> is the one byte HH.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::tokenizer {}

proc ::tokenizer::Fail {path msg} {
    return -code error -errorcode {LLM TOKENIZER} "tokenizer: $path: $msg"
}

# tokenizer load PATH VOCAB_SIZE
# Gives a dict: pieces (a list of byte strings), scores (a list of
# doubles), ids (a dict of each piece and its first id), and bytes (a
# list: the token of each byte value, or -1).
proc ::tokenizer::load {path n} {
    set size [file size $path]
    set f [open $path rb]
    fconfigure $f -translation binary
    set pieces {}
    set scores {}
    set ids {}
    try {
        set at 4
        if {[binary scan [read $f 4] i maxlen] != 1} {Fail $path "the file has no header"}
        if {$maxlen < 1 || $maxlen > 1024} {Fail $path "the longest piece length $maxlen is outside 1 to 1024"}
        for {set i 0} {$i < $n} {incr i} {
            if {$at + 8 > $size} {Fail $path "the file ends at token $i of $n"}
            binary scan [read $f 8] ri score len
            incr at 8
            if {$len < 0 || $len > $maxlen} {Fail $path "token $i has the length $len, and the limit is $maxlen"}
            if {$at + $len > $size} {Fail $path "the file ends in token $i"}
            set p [read $f $len]
            if {[string length $p] != $len} {Fail $path "the file ends in token $i"}
            incr at $len
            lappend pieces $p
            lappend scores $score
            if {![dict exists $ids $p]} {dict set ids $p $i}
        }
    } finally {
        close $f
    }
    if {$at != $size} {Fail $path "the file has [expr {$size - $at}] bytes after the last token"}
    dict create pieces $pieces scores $scores ids $ids
}

# Splits a byte string into UTF-8 characters. A byte that does not start
# a valid sequence is one character of its own.
proc ::tokenizer::Chars {b} {
    set out {}
    set n [string length $b]
    set i 0
    while {$i < $n} {
        scan [string index $b $i] %c c
        set k 1
        if {$c >= 0xF0 && $c < 0xF8} {set k 4} elseif {$c >= 0xE0} {set k 3} elseif {$c >= 0xC0} {set k 2}
        if {$c >= 0xF8} {set k 1}
        if {$i + $k > $n} {set k 1}
        for {set j 1} {$j < $k} {incr j} {
            scan [string index $b [expr {$i + $j}]] %c d
            if {($d & 0xC0) != 0x80} {set k 1; break}
        }
        lappend out [string range $b $i [expr {$i + $k - 1}]]
        incr i $k
    }
    return $out
}

# tokenizer encode TOK TEXT ?-bos 0|1? ?-eos 0|1?
# Gives the list of token ids of TEXT (a Tcl string).
proc ::tokenizer::encode {tok text args} {
    set bos 1
    set eos 0
    foreach {o v} $args {
        switch -- $o {
            -bos {set bos $v}
            -eos {set eos $v}
            default {error "tokenizer encode: unknown option \"$o\""}
        }
    }
    set ids [dict get $tok ids]
    set pieces [dict get $tok pieces]
    set scores [dict get $tok scores]
    set out {}
    if {$text ne ""} {
        lappend out [dict get $ids " "]
        foreach ch [Chars [encoding convertto utf-8 $text]] {
            if {[dict exists $ids $ch]} {
                lappend out [dict get $ids $ch]
            } else {
                foreach byte [split $ch ""] {
                    scan $byte %c c
                    lappend out [expr {$c + 3}]
                }
            }
        }
    }
    while 1 {
        set best -1e10
        set bi -1
        set bid -1
        set n [llength $out]
        for {set i 0} {$i < $n - 1} {incr i} {
            set s [lindex $pieces [lindex $out $i]][lindex $pieces [lindex $out [expr {$i + 1}]]]
            if {[dict exists $ids $s]} {
                set id [dict get $ids $s]
                if {[lindex $scores $id] > $best} {
                    set best [lindex $scores $id]
                    set bi $i
                    set bid $id
                }
            }
        }
        if {$bi < 0} break
        set out [lreplace $out $bi [expr {$bi + 1}] $bid]
    }
    if {$bos} {set out [linsert $out 0 1]}
    if {$eos} {lappend out 2}
    return $out
}

# tokenizer piece TOK PREV ID
# Gives the bytes of token ID after the token PREV.
proc ::tokenizer::piece {tok prev id} {
    set p [lindex [dict get $tok pieces] $id]
    if {$prev == 1 && [string index $p 0] eq " "} {set p [string range $p 1 end]}
    if {[regexp {^<0x([0-9A-Fa-f]{2})>$} $p -> hh]} {set p [binary format H2 $hh]}
    return $p
}

# tokenizer decode TOK IDS
# Gives the text of a list of ids as a Tcl string. The ids of BOS and EOS
# give no text.
proc ::tokenizer::decode {tok list} {
    set b ""
    set prev -1
    foreach id $list {
        if {$id != 1 && $id != 2} {append b [piece $tok $prev $id]}
        set prev $id
    }
    encoding convertfrom utf-8 $b
}

namespace eval ::tokenizer {
    namespace export load encode piece decode
    namespace ensemble create
}
