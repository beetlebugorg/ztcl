# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The back ends of the spec language that make code: the validator and
# the reference stepper of the bytecode (docs/dev/spec.md). Each one
# writes Tcl source from the declarations of `zs::load`.
#
# An expression becomes an operand of `expr`: a name of an instruction
# becomes a variable, a table of the code becomes `$::zsv::C(NAME)`, a
# function becomes a call of `::zsv::f_NAME`, and each quantifier
# becomes a proc of its own that gets each name in scope as an
# argument. The validation section of an instruction becomes the proc
# `::zsv::valid_NAME`. Its result is `fail TEXT`, or `ok` and the
# effect: the need, the push, the keeps flag, the target, the end flag,
# and the form of the marks after it. The step section becomes the proc
# `::zsv::step_NAME` of the reference stepper (`step.tcl`).
#
# The algorithms `flow` and `cycles` of the code rules are in
# `validate.tcl`: they read the effects that the generated procs give.

namespace eval zsgen {
    variable out ""
    variable qcount 0
    # The place of each field in a record of a table. A range of the
    # code is normalized to {start end targets depth}.
    variable fieldAt {op 0 x 1 a 2 b 3 c 4 kind 0 text 1 words 0 start 0 end 1 targets 2 depth 3}
    variable consts {}
    variable tables {}
    variable flowNames {depth reach marks}
}

proc zsgen::emit {text} {
    variable out
    append out $text \n
}

# A string as an operand of `expr`.
proc zsgen::strLit {s} {
    return "\"[string map {\\ \\\\ \" \\\" \[ \\\[ \$ \\\$ \n \\n} $s]\""
}

# Compiles expression `e` to a word of a command: a variable, a number,
# or a command substitution.
proc zsgen::cw {e env} {
    set t [ce $e $env]
    if {[regexp {^(\$[A-Za-z_:()0-9]+|-?[0-9]+)$} $t] || ([string index $t 0] eq "\[" && [info complete [string range $t 1 end-1]] && [string index $t end] eq "\]" && [matchedBracket $t])} {
        return $t
    }
    return "\[expr {$t}\]"
}

# True when the `[` at the start of t closes at its end.
proc zsgen::matchedBracket {t} {
    set depth 0
    set n [string length $t]
    for {set k 0} {$k < $n} {incr k} {
        set ch [string index $t $k]
        if {$ch eq "\\"} {incr k; continue}
        if {$ch eq "\["} {incr depth}
        if {$ch eq "\]"} {
            incr depth -1
            if {$depth == 0 && $k < $n - 1} {return 0}
        }
    }
    return 1
}

# Compiles expression `e` with the local names `env` to an operand of
# `expr`.
proc zsgen::ce {e env} {
    variable fieldAt
    variable consts
    variable tables
    variable flowNames
    switch -- [lindex $e 0] {
        int {return [lindex $e 1]}
        str {return [strLit [lindex $e 1]]}
        id {
            set n [lindex $e 1]
            if {$n in $env} {return "\$$n"}
            if {[dict exists $consts $n]} {return [dict get $consts $n]}
            if {$n in $tables} {return "\$::zsv::C($n)"}
            if {$n in $flowNames} {return "\$::zsv::$n"}
            error "no name $n"
        }
        call {
            set args {}
            foreach a [lindex $e 2] {lappend args [cw $a $env]}
            return "\[::zsv::f_[lindex $e 1] [join $args]\]"
        }
        bin {
            lassign $e - op l r
            set L [ce $l $env]
            set R [ce $r $env]
            switch -- $op {
                or {return "($L || $R)"}
                and {return "($L && $R)"}
                == {return "($L eq $R)"}
                != {return "($L ne $R)"}
                in {return "($L in $R)"}
                ++ {return "\[concat $L $R\]"}
                default {return "($L $op $R)"}
            }
        }
        not {return "!([ce [lindex $e 1] $env])"}
        neg {return "-([ce [lindex $e 1] $env])"}
        len {return "\[llength [cw [lindex $e 1] $env]\]"}
        idx {return "\[lindex [cw [lindex $e 1] $env] [cw [lindex $e 2] $env]\]"}
        field {
            return "\[lindex [cw [lindex $e 1] $env] [dict get $fieldAt [lindex $e 2]]\]"
        }
        list - set {
            set items {}
            foreach a [lindex $e 1] {lappend items [cw $a $env]}
            return "\[list [join $items]\]"
        }
        range {return "\[::zsv::range [cw [lindex $e 1] $env] [cw [lindex $e 2] $env]\]"}
        all - any {
            variable qcount
            lassign $e q v c body
            set name ::zsv::q[incr qcount]
            set inner [linsert $env end $v]
            set args {}
            foreach n $env {lappend args "\$$n"}
            if {$q eq "all"} {
                emit "proc $name {$env} {foreach $v [cw $c $env] {if {!([ce $body $inner])} {return 0}}; return 1}"
            } else {
                emit "proc $name {$env} {foreach $v [cw $c $env] {if {[ce $body $inner]} {return 1}}; return 0}"
            }
            return "\[$name [join $args]\]"
        }
    }
    error "unknown expression [lindex $e 0]"
}

# The text of an expression of the spec, for a message.
proc zsgen::show {e} {
    switch -- [lindex $e 0] {
        int {return [lindex $e 1]}
        str {return "\"[lindex $e 1]\""}
        id {return [lindex $e 1]}
        call {
            set args {}
            foreach a [lindex $e 2] {lappend args [show $a]}
            return "\$[lindex $e 1]([join $args {, }])"
        }
        bin {return "[show [lindex $e 2]] [lindex $e 1] [show [lindex $e 3]]"}
        not {return "not [show [lindex $e 1]]"}
        neg {return "-[show [lindex $e 1]]"}
        len {return "|[show [lindex $e 1]]|"}
        idx {return "[show [lindex $e 1]]\[[show [lindex $e 2]]\]"}
        field {return "[show [lindex $e 1]].[lindex $e 2]"}
        list {return "\[[join [lmap a [lindex $e 1] {show $a}] {, }]\]"}
        set {return "\{[join [lmap a [lindex $e 1] {show $a}] {, }]\}"}
        range {return "[show [lindex $e 1]] .. [show [lindex $e 2]]"}
        all - any {
            lassign $e q v c body
            return "$q $v in [show $c] : [show $body]"
        }
    }
    return ?
}

# Reads the names of the declarations.
proc zsgen::setup {decls} {
    variable consts {}
    variable tables {}
    variable out ""
    variable qcount 0
    foreach d $decls {
        switch -- [lindex $d 0] {
            const {dict set consts [lindex $d 1] [lindex $d 2]}
            table - field {lappend tables [lindex $d 1]}
        }
    }
}

proc zsgen::defs {decls} {
    foreach d $decls {
        if {[lindex $d 0] ne "def"} continue
        lassign $d - name params body
        emit "proc ::zsv::f_$name {$params} {expr {[ce $body $params]}}"
    }
}

# ---- The validator ----

proc zsgen::validStmts {op stmts env} {
    set code ""
    foreach s $stmts {
        switch -- [lindex $s 0] {
            prem {
                set msg [strLit "$op: [show [lindex $s 1]]"]
                append code "if {!([ce [lindex $s 1] $env])} {return \[list fail $msg\]}\n"
            }
            when {
                append code "if {[ce [lindex $s 1] $env]} {\n[validStmts $op [lindex $s 2] $env]}\n"
            }
            stack {
                append code "set need [cw [lindex $s 1] $env]\n"
                append code "set push [cw [lindex $s 2] $env]\n"
            }
            keeps {append code "set keeps 1\n"}
            end {append code "set end 1\n"}
            target {append code "set target [cw [lindex $s 1] $env]\n"}
            mark {
                switch -- [lindex $s 1] {
                    reads {
                        set msg [strLit "$op: the marks need ([show [lindex $s 2]], [show [lindex $s 3]]) on top"]
                        append code "if {!(\[llength \$marks\] > 0 && \[lindex \$marks end\] eq \[list [cw [lindex $s 2] $env] [cw [lindex $s 3] $env]\])} {return \[list fail $msg\]}\n"
                    }
                    makes {
                        append code "set mk \[list make [cw [lindex $s 2] $env] [cw [lindex $s 3] $env]\]\n"
                    }
                    check {
                        set msg [strLit "$op: [show [lindex $s 2]]"]
                        append code "if {!([ce [lindex $s 2] $env])} {return \[list fail $msg\]}\n"
                    }
                    keep {append code "set mk keep\n"}
                }
            }
        }
    }
    return $code
}

proc zsgen::validator {decls} {
    setup $decls
    emit "namespace eval ::zsv {}"
    emit "proc ::zsv::range {a b} {set o {}; for {set k \$a} {\$k < \$b} {incr k} {lappend o \$k}; return \$o}"
    defs $decls
    set env {pc x a b c d marks}
    foreach d $decls {
        if {[lindex $d 0] ne "instr"} continue
        lassign $d - op - valid
        set body "set need {}; set push {}; set keeps 0; set target -1; set end 0; set mk {}\n"
        append body [validStmts $op $valid $env]
        append body "if {\$need eq {}} {return \[list fail [strLit "$op: no stack form for x \$x"]\]}\n"
        append body "list ok \$need \$push \$keeps \$target \$end \$mk\n"
        emit "proc ::zsv::valid_$op {$env} {\n$body}"
    }
    # The code rules with premises: each one is a proc that gives "" or
    # the text of the failed premise.
    set pre {}
    set post {}
    foreach d $decls {
        if {[lindex $d 0] ne "rule"} continue
        lassign $d - name hs prems
        if {![llength $prems]} continue
        set body ""
        set usesFlow 0
        foreach p $prems {
            set msg [strLit "$name: [show [lindex $p 1]]"]
            set text [ce [lindex $p 1] {}]
            if {[usesNames [lindex $p 1] {depth reach marks}]} {set usesFlow 1}
            append body "if {!($text)} {return $msg}\n"
        }
        append body "return {}\n"
        set pname ::zsv::rule_[string map {/ _} $name]
        emit "proc $pname {} {\n$body}"
        if {$usesFlow} {lappend post $pname} else {lappend pre $pname}
    }
    emit "set ::zsv::preRules [list $pre]"
    emit "set ::zsv::postRules [list $post]"
    # The instructions that use a compute unit on a path: the cycle rule.
    set counting {}
    foreach d $decls {
        if {[lindex $d 0] ne "instr"} continue
        if {[charges [lindex $d 4]]} {lappend counting [lindex $d 1]}
    }
    emit "set ::zsv::counting [list $counting]"
    variable out
    return $out
}

# True when expression e reads one of the names.
proc zsgen::usesNames {e names} {
    if {[lindex $e 0] eq "id"} {return [expr {[lindex $e 1] in $names}]}
    if {[lindex $e 0] in {int str}} {return 0}
    foreach part [lrange $e 1 end] {
        if {[llength $part] > 1 || [lindex $part 0] in {int str id}} {
            if {[lindex $part 0] in {int str id call bin not neg len idx field list set range all any} && [usesNames $part $names]} {return 1}
            foreach sub $part {
                if {[llength $sub] > 1 && [usesNames $sub $names]} {return 1}
            }
        }
    }
    return 0
}

# True when a path of the step statements has `units` with no constant 0.
proc zsgen::charges {stmts} {
    foreach s $stmts {
        switch -- [lindex $s 0] {
            units {if {[lindex $s 1] ne {int 0}} {return 1}}
            if {if {[charges [lindex $s 2]] || [charges [lindex $s 3]]} {return 1}}
        }
    }
    return 0
}

# ---- The reference stepper ----
#
# A step proc reads and writes the state of `step.tcl`: the list
# `::zsr::stack`, the slots of `::zsr::slots`, `::zsr::next`, and
# `::zsr::units`. A builtin can raise a Tcl error: the step then ends
# with that error. `general` raises the error code ZSPEC GENERAL.

proc zsgen::stepStmts {stmts env} {
    set code ""
    foreach s $stmts {
        switch -- [lindex $s 0] {
            pop - peek {
                set vs [lindex $s 1]
                set k [llength $vs]
                append code "lassign \[lrange \$::zsr::stack end-[expr {$k - 1}] end\] [join $vs]\n"
                if {[lindex $s 0] eq "pop"} {
                    append code "set ::zsr::stack \[lrange \$::zsr::stack 0 end-$k\]\n"
                }
                lappend env {*}$vs
            }
            popn {
                set v [lindex $s 2]
                append code "set _n [cw [lindex $s 1] $env]\n"
                append code "set $v \[lrange \$::zsr::stack end-\[expr {\$_n - 1}\] end\]\n"
                append code "set ::zsr::stack \[lrange \$::zsr::stack 0 end-\$_n\]\n"
                lappend env $v
            }
            push {
                foreach e [lindex $s 1] {
                    append code "lappend ::zsr::stack [cw $e $env]\n"
                }
            }
            replace_top {
                append code "lset ::zsr::stack end [cw [lindex $s 1] $env]\n"
            }
            let {
                append code "set [lindex $s 1] [cw [lindex $s 2] $env]\n"
                lappend env [lindex $s 1]
            }
            write {append code "::zsv::f_write [cw [lindex $s 1] $env] [cw [lindex $s 2] $env]\n"}
            assign {append code "::zsv::f_assign [cw [lindex $s 1] $env] [cw [lindex $s 2] $env]\n"}
            write_elem - assign_from - assign_pass {
                set args {}
                foreach e [lrange $s 1 3] {lappend args "[cw $e $env]"}
                append code "::zsv::f_[lindex $s 0] [join $args]\n"
            }
            goto {append code "set ::zsr::next [cw [lindex $s 1] $env]\n"}
            units {append code "incr ::zsr::units [cw [lindex $s 1] $env]\n"}
            return {append code "set ::zsr::result [cw [lindex $s 1] $env]\nset ::zsr::next -1\n"}
            general {append code "return -code error -errorcode {ZSPEC GENERAL} [list [lindex $s 1]]\n"}
            if {
                set then [stepStmts [lindex $s 2] $env]
                set else [stepStmts [lindex $s 3] $env]
                append code "if {[ce [lindex $s 1] $env]} {\n$then} else {\n$else}\n"
            }
        }
    }
    return $code
}

proc zsgen::stepper {decls} {
    setup $decls
    emit "namespace eval ::zsv {}"
    emit "proc ::zsv::range {a b} {set o {}; for {set k \$a} {\$k < \$b} {incr k} {lappend o \$k}; return \$o}"
    defs $decls
    set env {pc x a b c}
    foreach d $decls {
        if {[lindex $d 0] ne "instr"} continue
        lassign $d - op - - step
        emit "proc ::zsv::step_$op {$env} {\n[stepStmts $step $env]}"
    }
    variable out
    return $out
}
