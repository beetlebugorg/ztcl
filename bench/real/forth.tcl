# A small Forth interpreter: words, a data stack, a return stack for
# loops, IF ELSE THEN, and user definitions. It runs a program that
# finds the primes below 30,000, sums the Collatz steps of 1 to 3,000,
# and prints the results.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set program {
    : SQUARE DUP * ;
    : PRIME? ( n -- f )
        DUP 2 < IF DROP 0 EXIT THEN
        DUP 4 < IF DROP 1 EXIT THEN
        DUP 2 MOD 0 = IF DROP 0 EXIT THEN
        3 BEGIN 2DUP SQUARE >= WHILE
            2DUP MOD 0 = IF 2DROP 0 EXIT THEN
            2 +
        REPEAT 2DROP 1 ;
    : COUNT-PRIMES ( n -- c ) 0 SWAP 0 DO I PRIME? + LOOP ;
    : COLLATZ ( n -- steps )
        0 SWAP BEGIN DUP 1 > WHILE
            DUP 2 MOD IF 3 * 1 + ELSE 2 / THEN
            SWAP 1 + SWAP
        REPEAT DROP ;
    : SUM-COLLATZ ( n -- s ) 0 SWAP 1 + 1 DO I COLLATZ + LOOP ;
    30000 COUNT-PRIMES . CR
    3000 SUM-COLLATZ . CR
    10 0 DO I SQUARE . LOOP CR
}

# Compiles a list of tokens to a list of instructions {op arg}, with the
# jumps resolved. Definitions go in the dict `words`.
proc compile {tokens} {
    set code {}
    set ctl {}
    set n [llength $tokens]
    for {set i 0} {$i < $n} {incr i} {
        set t [lindex $tokens $i]
        switch -- $t {
            ( { while {[lindex $tokens $i] ne ")"} { incr i } }
            IF { lappend ctl [llength $code]; lappend code {jz 0} }
            ELSE {
                set at [lindex $ctl end]
                lset ctl end [llength $code]
                lappend code {jmp 0}
                lset code $at [list jz [llength $code]]
            }
            THEN {
                set at [lindex $ctl end]
                set ctl [lrange $ctl 0 end-1]
                lset code $at [list [lindex $code $at 0] [llength $code]]
            }
            BEGIN { lappend ctl [llength $code] }
            WHILE { lappend ctl [llength $code]; lappend code {jz 0} }
            REPEAT {
                set w [lindex $ctl end]
                set b [lindex $ctl end-1]
                set ctl [lrange $ctl 0 end-2]
                lappend code [list jmp $b]
                lset code $w [list jz [llength $code]]
            }
            DO { lappend code {do 0}; lappend ctl [llength $code] }
            LOOP {
                set b [lindex $ctl end]
                set ctl [lrange $ctl 0 end-1]
                lappend code [list loop $b]
            }
            default {
                if {[string is entier -strict $t]} {
                    lappend code [list lit $t]
                } else {
                    lappend code [list call $t]
                }
            }
        }
    }
    return $code
}

proc run {code} {
    global words stack rstack out
    set pc 0
    set n [llength $code]
    while {$pc < $n} {
        lassign [lindex $code $pc] op arg
        incr pc
        switch -- $op {
            lit { lappend stack $arg }
            jz {
                set f [lindex $stack end]
                set stack [lreplace $stack end end]
                if {!$f} { set pc $arg }
            }
            jmp { set pc $arg }
            do {
                lassign [lrange $stack end-1 end] limit start
                set stack [lreplace $stack end-1 end]
                lappend rstack $limit $start
            }
            loop {
                set i [expr {[lindex $rstack end] + 1}]
                if {$i < [lindex $rstack end-1]} {
                    lset rstack end $i
                    set pc $arg
                } else {
                    set rstack [lreplace $rstack end-1 end]
                }
            }
            call {
                switch -- $arg {
                    + - - - * - / - MOD - = - < - > - >= {
                        lassign [lrange $stack end-1 end] a b
                        set stack [lreplace $stack end-1 end]
                        switch -- $arg {
                            + { lappend stack [expr {$a + $b}] }
                            - { lappend stack [expr {$a - $b}] }
                            * { lappend stack [expr {$a * $b}] }
                            / { lappend stack [expr {$a / $b}] }
                            MOD { lappend stack [expr {$a % $b}] }
                            = { lappend stack [expr {$a == $b ? -1 : 0}] }
                            < { lappend stack [expr {$a < $b ? -1 : 0}] }
                            > { lappend stack [expr {$a > $b ? -1 : 0}] }
                            >= { lappend stack [expr {$a >= $b ? -1 : 0}] }
                        }
                    }
                    DUP { lappend stack [lindex $stack end] }
                    DROP { set stack [lreplace $stack end end] }
                    SWAP {
                        lassign [lrange $stack end-1 end] a b
                        set stack [lreplace $stack end-1 end $b $a]
                    }
                    2DUP { lappend stack {*}[lrange $stack end-1 end] }
                    2DROP { set stack [lreplace $stack end-1 end] }
                    I { lappend stack [lindex $rstack end] }
                    . {
                        append out [lindex $stack end] " "
                        set stack [lreplace $stack end end]
                    }
                    CR { append out \n }
                    EXIT { return }
                    default { run [dict get $words $arg] }
                }
            }
        }
    }
}

set words {}
set stack {}
set rstack {}
set out ""
set main {}
set tokens [regexp -all -inline {\S+} $program]
for {set i 0} {$i < [llength $tokens]} {incr i} {
    if {[lindex $tokens $i] eq ":"} {
        set name [lindex $tokens [incr i]]
        set body {}
        while {[lindex $tokens [incr i]] ne ";"} { lappend body [lindex $tokens $i] }
        dict set words $name [compile $body]
    } else {
        lappend main [lindex $tokens $i]
    }
}
run [compile $main]
puts -nonewline $out
