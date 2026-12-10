# Generates text with a llama2.c model and prints each token as it comes.
#
#   ztcl --allow file,channels,clock --tclsh generate.tcl \
#       ?-prompt TEXT? ?-seed N? ?-temp T? ?-topp P? ?-steps N? \
#       ?-model PATH? ?-tokenizer PATH?
#
# At the end it prints the counts and the times on stderr when the script
# has the clock.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

source [file join [file dirname [info script]] lib llm.tcl]
set o [dict merge [list -prompt "" -seed 42 -temp 1.0 -topp 0.9 -steps 256 \
    -model [file join $::llm::home data stories15M.bin] \
    -tokenizer [file join $::llm::home data tokenizer.bin]] $argv]
set clock [expr {[info commands clock] ne ""}]
proc now {} {if {$::clock} {clock microseconds} else {return 0}}
set t0 [now]
lassign [llm open [dict get $o -model] [dict get $o -tokenizer]] m tok
set t1 [now]
set g [llm start $m $tok [dict get $o -prompt] -seed [dict get $o -seed] \
    -temp [dict get $o -temp] -topp [dict get $o -topp] -steps [dict get $o -steps]]
puts -nonewline [dict get $o -prompt]
set first 0
set n 0
while {![dict get $g done]} {
    set b [llm step g]
    if {!$first && [llength [dict get $g out]]} {set first [now]}
    if {$b ne ""} {
        puts -nonewline [encoding convertfrom utf-8 $b]
        flush stdout
    }
    incr n
}
set t2 [now]
puts ""
if {$clock} {
    if {!$first} {set first $t2}
    set gen [llength [dict get $g out]]
    # The first token is the first sampled token: its time has the prompt.
    # The decode rate counts the tokens after it.
    puts stderr [format "load_ms %.1f first_token_ms %.1f steps %d new_tokens %d decode_tok_s %.2f all_steps_tok_s %.2f" \
        [expr {($t1 - $t0) / 1e3}] [expr {($first - $t1) / 1e3}] $n $gen \
        [expr {($gen - 1) * 1e6 / max(1, $t2 - $first)}] [expr {$n * 1e6 / max(1, $t2 - $t1)}]]
}
