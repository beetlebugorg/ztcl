# The package of the prototype: it sources the reader, the tokenizer, and
# the model, and adds `llm generate`, a generator in steps.
#
# A generator is a dict: the model, the tokenizer, the cache, the tokens
# so far, the position, the random state, and the options. `llm step GEN`
# runs one forward pass and gives the new generator. So a caller can run
# one step for each event of an event loop.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::llm {}
set ::llm::home [file dirname [file dirname [file normalize [info script]]]]
source [file join $::llm::home lib checkpoint.tcl]
source [file join $::llm::home lib tokenizer.tcl]
source [file join $::llm::home lib llama.tcl]

# llm open CKPT TOKENIZER: gives {model tokenizer}.
proc ::llm::open {ckpt tokpath} {
    set m [llama load [checkpoint read $ckpt]]
    set tok [tokenizer load $tokpath [dict get $m config vocab_size]]
    list $m $tok
}

# llm start MODEL TOK PROMPT ?-seed N? ?-temp T? ?-topp P? ?-steps N?
proc ::llm::start {m tok prompt args} {
    set o [dict merge {-seed 42 -temp 1.0 -topp 0.9 -steps 256} $args]
    set steps [expr {min([dict get $o -steps], [dict get $m config seq_len])}]
    set ids [tokenizer encode $tok $prompt]
    dict create m $m tok $tok cache [llama state $m] prompt $ids out {} \
        tok_id [lindex $ids 0] pos 0 rng [llama rng [dict get $o -seed]] \
        temp [dict get $o -temp] topp [dict get $o -topp] steps $steps done 0
}

# llm step GENVAR: runs one forward pass. Gives the bytes of the new
# token (empty for a prompt token or at the end), and sets done at the end.
proc ::llm::step {genvar} {
    upvar 1 $genvar g
    if {[dict get $g done]} {return ""}
    set m [dict get $g m]
    set cache [dict get $g cache]
    dict set g cache {}
    set pos [dict get $g pos]
    set cur [dict get $g tok_id]
    set logits [llama forward $m cache $cur $pos]
    dict set g cache $cache
    incr pos
    dict set g pos $pos
    set prompt [dict get $g prompt]
    set text ""
    if {$pos < [llength $prompt]} {
        set next [lindex $prompt $pos]
    } else {
        set r [dict get $g rng]
        set next [llama sample $logits r [dict get $g temp] [dict get $g topp]]
        dict set g rng $r
        if {$next == 1} {
            dict set g done 1
            return ""
        }
        dict lappend g out $next
        set text [tokenizer piece [dict get $g tok] $cur $next]
    }
    dict set g tok_id $next
    if {$pos >= [dict get $g steps]} {dict set g done 1}
    return $text
}

namespace eval ::llm {
    namespace export open start step
    namespace ensemble create
}
