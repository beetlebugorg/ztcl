# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The validator of the bytecode, made from the spec (docs/dev/spec.md),
# and its check against the verifier of the JIT (src/jit/verify.zig).
#
#   ztcl --allow file,channels --tclsh tools/spec/validate.tcl dump DIR...
#   ztcl --allow file,channels --tclsh tools/spec/validate.tcl mutate DIR... ?-n N? ?-seed S?
#   ztcl --allow file,channels --tclsh tools/spec/validate.tcl gen OUT
#
# `dump` reads each record of `--spec-dump` (a raw `Code` and the result
# of verify.zig on it), runs the validator of the spec on the code, and
# compares the two results: accept or reject, and the stack depth at
# each instruction. `mutate` changes one field of each of N records to a
# value at the edge of its range, runs both validators on the result
# (verify.zig through `ztcl::disasm verify`), and lists each code that
# one accepts and the other rejects, with the rule of the spec that
# rejects it. `gen` writes the generated validator to OUT, to read.
#
# The validator is the generated procs of gen.tcl and two algorithms of
# the code rules: `flow`, the work list of the stack depths and the
# marks, and `cycles`, the search for a cycle that uses no compute unit.
# Both follow the rule text of spec/vm.zs.

set here [file dirname [file normalize [info script]]]
source [file join $here zs.tcl]
source [file join $here gen.tcl]

namespace eval zsv {
    variable C
    variable depth {}
    variable reach {}
    variable marks {}
    variable ops {}
    variable root [file dirname [file dirname $::here]]
    variable verbose 0
}

# ---- The enumerations of src/expr.zig ----

proc zsv::enumOf {text name} {
    set at [string first "pub const $name = enum" $text]
    set end [string first "\n\};" $text $at]
    # An enum on one line ends on that line.
    set eol [string first "\n" $text $at]
    set close [string first "\}" $text $at]
    if {$close < $eol} {set end [expr {$close - 1}]}
    set body [string range $text $at $end]
    # The first line has the head of the enum.
    set body [string range $body [string first "\{" $body]+1 end]
    set out {}
    foreach line [split $body \n] {
        set line [string trim $line]
        if {[string match //* $line] || [string match pub* $line]} continue
        foreach w [split $line ,] {
            set w [string trim $w]
            if {[regexp {^[a-z_0-9]+$} $w]} {lappend out $w}
        }
    }
    return $out
}

proc zsv::loadEnums {} {
    variable root
    variable binops
    variable unops
    variable funcs
    variable arity {}
    set f [open [file join $root src expr.zig]]
    set text [read $f]
    close $f
    set binops [enumOf $text BinOp]
    set unops [enumOf $text UnOp]
    set funcs [enumOf $text Func]
    # The arity switch of Func: `.name, ... => .{ lo, hi }`.
    set at [string first "pub fn arity(f: Func)" $text]
    set body [string range $text $at [string first "\n    \}" $text $at]]
    foreach f $funcs {dict set arity $f {1 1}}
    foreach line [split $body \n] {
        if {[regexp {^\s*(\.[a-z_0-9, .]+)=> \.\{ (\d+), (.+) \},} $line - names lo hi]} {
            if {![string is integer $hi]} {set hi 1000000}
            foreach n [split $names ,] {
                set n [string trim [string trim $n] .]
                dict set arity $n [list $lo $hi]
            }
        }
    }
}

# ---- The builtins of the validation rules ----

proc zsv::f_is_binop {x} {expr {$x < [llength $::zsv::binops]}}
proc zsv::f_is_compare {x} {expr {[lindex $::zsv::binops $x] in {lt gt le ge eq ne}}}
proc zsv::f_is_unop {x} {expr {$x < [llength $::zsv::unops]}}
proc zsv::f_is_func {x} {expr {$x < [llength $::zsv::funcs]}}
proc zsv::f_func_arity_ok {x n} {
    lassign [dict get $::zsv::arity [lindex $::zsv::funcs $x]] lo hi
    expr {$n >= $lo && $n <= $hi}
}
proc zsv::f_is_op {op} {expr {$op in $::zsv::ops}}
proc zsv::f_pow2 {n} {expr {$n > 0 && ($n & ($n - 1)) == 0}}
proc zsv::f_slice {l a b} {lrange $l $a [expr {$b - 1}]}
proc zsv::f_below {m d} {
    set out {}
    foreach p $m {if {[lindex $p 0] + 1 < $d} {lappend out $p}}
    return $out
}
proc zsv::f_last {l} {lindex $l end}
proc zsv::f_second_last {l} {lindex $l end-1}
proc zsv::f_is_lit_entry {e} {expr {($e & 0x80000000) != 0}}
proc zsv::f_lit_entry {e} {expr {$e & 0x7fffffff}}
proc zsv::f_main_end {} {
    set k [llength $::zsv::C(ins)]
    while {$k > 0 && [lindex $::zsv::C(ins) $k-1 0] ne "ret"} {incr k -1}
    return $k
}

# ---- The code ----

# Loads a raw form of `ztcl::disasm raw` into C. An opcode that is a
# number becomes its name, or stays a number when no op has it.
proc zsv::loadCode {raw} {
    variable C
    variable ops
    array unset C
    foreach k {ins lits sites tables ranges names} {set C($k) {}}
    foreach k {words nodes params max_stack named hints} {set C($k) 0}
    dict for {k v} $raw {set C($k) $v}
    set ins {}
    foreach i $C(ins) {
        set op [lindex $i 0]
        if {[string is integer -strict $op] && $op >= 0 && $op < [llength $ops]} {lset i 0 [lindex $ops $op]}
        lappend ins $i
    }
    set C(ins) $ins
    # The counts of the raw form become lists of the same length.
    foreach k {words nodes hints} {
        set n [expr {min($C($k), 70000)}]
        set C($k) [lrepeat $n 0]
    }
    set C(max_stack_of) $C(max_stack)
    set rs {}
    foreach r $C(ranges) {
        lassign $r start end kind brk cont dep
        set targets {}
        if {$kind eq "loop"} {
            foreach t [list $brk $cont] {if {$t >= 0} {lappend targets $t}}
        } else {set dep 0}
        lappend rs [list $start $end $targets $dep]
    }
    set C(ranges) $rs
}

# ---- The algorithm `flow` (rule code/flow) ----

# Gives "" or the text of the failed rule. Sets depth, reach, and marks.
proc zsv::flow {} {
    variable C
    variable depth
    variable reach
    variable marks
    set n [llength $C(ins)]
    set depth [lrepeat $n -1]
    set reach [lrepeat $n 0]
    set marks [lrepeat $n {}]
    lset depth 0 0
    set work {0}
    set top [expr {$C(max_stack) - 1}]
    while {[llength $work]} {
        set pc [lindex $work end]
        set work [lrange $work 0 end-1]
        lset reach $pc 1
        lassign [lindex $C(ins) $pc] op x a b c
        if {$op ni $::zsv::ops} {return "code/opcodes: $pc"}
        set d [lindex $depth $pc]
        set m [lindex $marks $pc]
        set r [valid_$op $pc $x $a $b $c $d $m]
        if {[lindex $r 0] eq "fail"} {return "[lindex $r 1] (at $pc)"}
        lassign $r - need push keeps target end mk
        if {$d < $need} {return "code/flow: depth $d below the need $need of $op at $pc"}
        set after [expr {$d - $need + $push}]
        if {$after > $top} {return "code/flow: depth $after above the stack size at $pc"}
        if {[lindex $mk 0] eq "make"} {
            set m [f_below $m [lindex $mk 1]]
            lappend m [lrange $mk 1 2]
        } elseif {$mk ne "keep" && !$keeps} {
            set m [f_below $m [expr {$d - $need}]]
        }
        set succ {}
        if {!$end} {lappend succ [expr {$pc + 1}]}
        if {$target >= 0} {lappend succ $target}
        foreach s $succ {
            if {$s >= $n} {return "code/flow: successor $s of $pc is no instruction"}
            if {[lindex $depth $s] < 0} {
                lset depth $s $after
                lset marks $s $m
                lappend work $s
            } elseif {[lindex $depth $s] != $after || [lindex $marks $s] ne $m} {
                return "code/flow: two paths to $s give other depths or marks"
            }
        }
    }
    return ""
}

# ---- The algorithm `cycles` (rule code/units) ----

# True when the reached instructions that use no compute unit have a
# cycle. The successors are those of the effects of `flow`.
proc zsv::cycles {} {
    variable C
    variable reach
    set n [llength $C(ins)]
    set succ [lrepeat $n {}]
    for {set pc 0} {$pc < $n} {incr pc} {
        if {![lindex $reach $pc]} continue
        lassign [lindex $C(ins) $pc] op x a b c
        set r [valid_$op $pc $x $a $b $c [lindex $::zsv::depth $pc] [lindex $::zsv::marks $pc]]
        lassign $r - need push keeps target end
        set s {}
        if {!$end} {lappend s [expr {$pc + 1}]}
        if {$target >= 0} {lappend s $target}
        lset succ $pc $s
    }
    # 0: not seen, 1: on the path, 2: done.
    set color [lrepeat $n 0]
    for {set root 0} {$root < $n} {incr root} {
        if {![lindex $reach $root] || [lindex $color $root] != 0} continue
        if {[lindex $C(ins) $root 0] in $::zsv::counting} continue
        lset color $root 1
        set path [list [list $root 0]]
        while {[llength $path]} {
            lassign [lindex $path end] pc k
            set ss [lindex $succ $pc]
            if {$k >= [llength $ss]} {
                lset color $pc 2
                set path [lrange $path 0 end-1]
                continue
            }
            lset path end 1 [expr {$k + 1}]
            set s [lindex $ss $k]
            if {[lindex $C(ins) $s 0] in $::zsv::counting} continue
            switch -- [lindex $color $s] {
                1 {return 1}
                2 {}
                default {
                    lset color $s 1
                    lappend path [list $s 0]
                }
            }
        }
    }
    return 0
}

# Validates the code in C. Gives {ok DEPTHS} or {fail TEXT}.
proc zsv::validate {} {
    variable depth
    foreach r $::zsv::preRules {
        if {[catch {$r} msg]} {return [list fail "error in $r: $msg"]}
        if {$msg ne ""} {return [list fail $msg]}
    }
    set msg [flow]
    if {$msg ne ""} {return [list fail $msg]}
    foreach r $::zsv::postRules {
        set msg [$r]
        if {$msg ne ""} {return [list fail $msg]}
    }
    if {[cycles]} {return [list fail "code/units: a cycle with no compute unit"]}
    list ok $depth
}

# ---- Setup ----

proc zsv::setup {} {
    variable root
    variable ops
    loadEnums
    set ops [zs::opsOf [file join $root src vm.zig]]
    set decls [zs::load [file join $root spec vm.zs]]
    set errs [zs::check $decls [file join $root src vm.zig]]
    if {[llength $errs]} {error "spec/vm.zs: [join $errs \n]"}
    set ::zsv::decls $decls
    set src [zsgen::validator $decls]
    namespace eval :: $src
    return $src
}

# The records of the files of a dump folder.
proc zsv::records {dirs} {
    set out {}
    foreach dir $dirs {
        foreach f [lsort [glob -nocomplain -directory $dir *.zsd]] {
            set ch [open $f]
            # A literal can have bytes that are no UTF-8: each byte is a
            # character here, and the validator reads no text.
            fconfigure $ch -encoding iso8859-1
            set line [read $ch]
            close $ch
            lappend out [string map {\\n \n \\\\ \\} [string trimright $line \n]]
        }
    }
    return $out
}

# ---- The commands ----

proc zsv::cmdDump {dirs} {
    set n 0
    set agree 0
    set diffs {}
    set seen {}
    foreach rec [records $dirs] {
        lassign $rec raw want
        set key $raw
        if {[dict exists $seen $key]} continue
        dict set seen $key 1
        incr n
        loadCode $raw
        set got [validate]
        if {[lindex $got 0] eq [lindex $want 0] && ([lindex $got 0] eq "fail" || [lindex $got 1] eq [lindex $want 1])} {
            incr agree
        } else {
            lappend diffs [list $got $want $raw]
        }
    }
    set named 0
    set ok 0
    set opsSeen {}
    foreach rec [dict keys $seen] {
        if {[dict get $rec named]} {incr named}
        foreach i [dict get $rec ins] {dict set opsSeen [lindex $i 0] 1}
    }
    puts "codes $n ($named named), same result $agree, differences [llength $diffs], instructions seen [dict size $opsSeen]"
    set k 0
    foreach d $diffs {
        lassign $d got want raw
        puts "  spec: [lindex $got 0] [string range [lindex $got 1] 0 200]"
        puts "  verify.zig: [lindex $want 0]"
        puts "  ins: [string range [dict get $raw ins] 0 300]"
        if {[incr k] >= 10} break
    }
    # The opcodes that the dump covers.
    return [llength $diffs]
}

# The values at the edge of the range of a field: the count of its
# table, one less, one more, 0, and the largest number. Field c of an
# instruction is 16 bits, and a change of it stops at 65535.
proc zsv::edges {lim} {
    lsort -unique -integer [list 0 1 [expr {max($lim - 1, 0)}] $lim [expr {$lim + 1}] 255 65535 4294967295]
}

proc zsv::cmdMutate {dirs count seed} {
    variable ops
    package require ztcl::disasm
    expr {srand($seed)}
    set recs [records $dirs]
    if {![llength $recs]} {error "no records"}
    set tries 0
    set same 0
    # The differences, by the text of the spec rule that failed.
    set byRule {}
    set examples {}
    for {set t 0} {$t < $count} {incr t} {
        set rec [lindex $recs [expr {int(rand() * [llength $recs])}]]
        set raw [lindex $rec 0]
        set ins [dict get $raw ins]
        if {![llength $ins]} continue
        set pc [expr {int(rand() * [llength $ins])}]
        # Half the changes go to an instruction with an operand form
        # (x, a table, or an arity) when the code has one.
        if {rand() < 0.5} {
            set rare [lsearch -all -regexp -index 0 $ins {^(access|str_eq_jump|mathfunc|var_exists|lappend_items|foreach_next|foreach_next_lists|lindex_slots|lset|guard_n)$}]
            if {[llength $rare]} {set pc [lindex $rare [expr {int(rand() * [llength $rare])}]]}
        }
        set i [lindex $ins $pc]
        set f [expr {int(rand() * 6)}]
        # The limits of the fields: the counts of the tables.
        set lims [list [llength $ins] [llength [dict get $raw lits]] [llength [dict get $raw names]] \
            [llength [dict get $raw tables]] [llength [dict get $raw sites]] [dict get $raw max_stack]]
        set lim [lindex $lims [expr {int(rand() * [llength $lims])}]]
        set es [edges $lim]
        set v [lindex $es [expr {int(rand() * [llength $es])}]]
        switch -- $f {
            0 {lset i 0 [expr {rand() < 0.1 ? 200 : [lindex $ops [expr {int(rand() * [llength $ops])}]]}]}
            1 {lset i 1 [expr {rand() < 0.7 ? int(rand() * 12) : $v % 256}]}
            2 {lset i 2 $v}
            3 {lset i 3 $v}
            4 {lset i 4 [expr {min($v, 65535)}]}
            5 {
                # A change of a table entry or of the stack size.
                if {rand() < 0.5 && [llength [dict get $raw tables]]} {
                    set tb [dict get $raw tables]
                    set k [expr {int(rand() * [llength $tb])}]
                    set row [lindex $tb $k]
                    if {[llength $row]} {
                        lset row [expr {int(rand() * [llength $row])}] $v
                        lset tb $k $row
                        dict set raw tables $tb
                    }
                } elseif {rand() < 0.5} {
                    dict set raw max_stack [expr {max([dict get $raw max_stack] - 1, 0)}]
                } else {
                    # Named code: the slots become names with hints.
                    dict set raw named 1
                    dict set raw hints [llength [dict get $raw names]]
                }
            }
        }
        lset ins $pc $i
        dict set raw ins $ins
        incr tries
        set want [lindex [ztcl::disasm verify $raw] 0]
        loadCode $raw
        set got [validate]
        if {[lindex $got 0] eq $want} {incr same; continue}
        regsub { \(at \d+\)$} [lindex $got 1] {} rule
        if {$want eq "fail"} {set rule "verify.zig rejects, the spec accepts"}
        dict incr byRule $rule
        if {![dict exists $examples $rule]} {dict set examples $rule [list $pc $raw $i]}
    }
    puts "mutations $tries, same result $same, differences [expr {$tries - $same}]"
    dict for {rule k} $byRule {
        puts "  $k: $rule"
        lassign [dict get $examples $rule] pc raw i
        puts "     example: pc $pc, $i"
        if {$::zsv::verbose} {puts "     code: $raw"}
    }
}

proc zsv::main {argv} {
    set cmd [lindex $argv 0]
    set src [setup]
    switch -- $cmd {
        gen {
            set f [open [lindex $argv 1] w]
            puts $f $src
            close $f
        }
        dump {exit [expr {[cmdDump [lrange $argv 1 end]] > 0}]}
        mutate {
            set dirs {}
            set count 2000
            set seed 1
            for {set k 1} {$k < [llength $argv]} {incr k} {
                set a [lindex $argv $k]
                switch -- $a {
                    -n {set count [lindex $argv [incr k]]}
                    -seed {set seed [lindex $argv [incr k]]}
                    -v {set ::zsv::verbose 1}
                    default {lappend dirs $a}
                }
            }
            cmdMutate $dirs $count $seed
        }
        default {
            puts stderr "usage: validate.tcl dump DIR... | mutate DIR... ?-n N? ?-seed S? | gen OUT"
            exit 2
        }
    }
}

if {[info exists argv0] && [file tail $argv0] eq "validate.tcl"} {zsv::main $argv}
