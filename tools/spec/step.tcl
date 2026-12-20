# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The reference stepper of the bytecode, made from the step rules of the
# spec (docs/dev/spec.md), the test generator of each instruction, and
# the check of three ways to run a case: the interpreter, the JIT, and
# the step rules.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/spec/step.tcl ?-ztcl PATH? ?-keep DIR? ?OP ...?
#
# For each template of `cases` below, the tool compiles the proc `t` in
# this process (`ztcl::disasm raw`) and checks that its code has the
# instruction of the template. It makes the arguments from the edge
# values of the domains, each one in up to three internal forms: the
# text, the number of `expr`, and the list of `lrange`. Then it runs each
# case three ways:
#
#   1. the `ztcl` program with --no-jit (the interpreter);
#   2. the `ztcl` program with --jit-threshold 0 --no-jit-tier2 (tier 1),
#      and with --jit-threshold 0 --jit-tier2-count 2 (tier 2 of loops);
#   3. the reference stepper: the step procs of gen.tcl on the code of
#      `t`, with each builtin a command of Tcl.
#
# A case gives its result code, its result or its error text, and its
# compute units (`info cmdcount` around the call). The tool prints each
# case where the three ways differ, under the instruction of the
# template. A code with an instruction of the general path (`general`
# in the spec) stops the stepper: such a case compares 1 and 2 only.
# The units of 3 count only the body of `t`. The difference of the
# units of 1 and 3 must be the same for each case, as the call of `t`
# adds the same units each time.

set here [file dirname [file normalize [info script]]]
source [file join $here validate.tcl]

namespace eval zsr {
    variable stack {}
    variable next 0
    variable units 0
    variable result ""
    # The slots: a value, or an array as a dict in `arr`.
    variable slot
    variable arr
}

# ---- The edge values ----

namespace eval zsr {
    variable domains {
        int {0 1 -1 7 9223372036854775807 -9223372036854775808 9223372036854775806 2147483647 -2147483648 4294967296}
        num {0 -0 0x10 0o17 0b101 " 7" "7 " 1e3 1.5 -0.0 9223372036854775808 -9223372036854775809 18446744073709551616 "" abc 1_000 0x Inf}
        bool {0 1 true false yes no on off 2 -1 0.0 abc ""}
        list {"" a "a b c" "{a b} c" "a\\ b" "\{" "a {} b" "  x  " "a\nb"}
        str {"" a abc "a b" "été" "\U0001F600" "a\u0000b" "-" "*"}
        idx {0 1 -1 2 end end-1 end+1 1+1 100 9223372036854775807 x ""}
        dict {"" "a 1 b 2" "a 1 a 2" "a" "{a b} 1"}
        key {a b "a b" "" 1}
        pat {a* * "" ?b {[ab]} a}
        small {0 1 2 -1 3}
    }
    # The templates: an instruction, the parameters of `t` with their
    # domains, and the body. `x` is the `x` of the instruction when the
    # template needs one form.
    variable cases {
        push        {}                       {return abc}
        push_empty  {}                       {return}
        pop         {a int}                  {set b $a; return $b}
        load        {a str}                  {set b $a}
        store       {a str}                  {set b [set c $a]}
        store_pop   {a str}                  {set b $a; return $b}
        access      {l list}                 {llength $l}
        access      {l list k idx}           {lindex $l $k}
        access      {s str}                  {string length $s}
        access      {s str k idx}            {string index $s $k}
        access      {d dict k key}           {dict get $d $k}
        access      {d dict k key}           {dict exists $d $k}
        access      {d dict}                 {dict size $d}
        access      {l list f idx t idx}     {lrange $l $f $t}
        access      {l list f idx t idx}     {lassign [lrange $l $f $t] p q; list $p $q}
        guard       {a int}                  {incr a}
        step        {n small}                {set r 0; while {$n > 0} {list $r; incr n -1}; return $n}
        jump        {c bool}                 {if {$c} {set r y} else {set r n}; return $r}
        jump_false  {c bool}                 {if {$c} {return y} else {return n}}
        jump_true   {a bool b bool}          {expr {$a || $b}}
        to_bool     {a bool b bool}          {expr {$a && $b}}
        concat      {a str b str}            {return "$a$b"}
        binary      {a num b num}            {expr {($a+0) * ($b+0)}}
        binary      {a num b num}            {expr {($a+0) - ($b+0)}}
        binary      {a num b num}            {expr {($a+0) / ($b+0)}}
        binary      {a num b num}            {expr {($a+0) % ($b+0)}}
        binary      {a num b num}            {expr {($a+0) ** ($b+0)}}
        binary      {a num b small}          {expr {($a+0) << ($b+0)}}
        binary      {a num b num}            {expr {($a+0) < ($b+0)}}
        unary       {a num}                  {expr {-$a}}
        unary       {a num}                  {expr {~$a}}
        unary       {a bool}                 {expr {!$a}}
        number_form {a num}                  {expr {$a}}
        incr        {a int}                  {incr a; return $a}
        incr        {a num}                  {incr a -2147483648}
        incr_value  {a int n int}            {incr a $n}
        incr_value  {a num n num}            {incr a $n}
        lappend     {l list v str}           {lappend l $v}
        lappend_items {l list v str w str}   {lappend l $v $w}
        lappend_items {l list m list}        {lappend l {*}$m}
        ret         {a str}                  {return $a}
        foreach_init {l list}                {set s {}; foreach x $l {append s <$x>}; return $s}
        foreach_next {l list}                {set s {}; foreach {x y} $l {append s <$x,$y>}; return $s}
        foreach_next {d dict}                {set s {}; dict for {k v} $d {append s <$k=$v>}; return $s}
        incr_drop   {a num}                  {incr a 5; return $a}
        bin_vv      {a num b num}            {expr {$a + $b}}
        bin_vv      {a num b num}            {expr {$a * $b}}
        bin_vv      {a num b num}            {expr {$a == $b}}
        bin_vv      {a str b str}            {expr {$a eq $b}}
        bin_vv      {a int b int}            {expr {$a - $b}}
        bin_vv      {a int b small}          {expr {$a >> $b}}
        bin_vi      {a num}                  {expr {$a + 3}}
        bin_vi      {a int}                  {expr {$a * 2}}
        bin_vi      {a int}                  {expr {$a % 3}}
        jf_vv       {a num b num}            {if {$a < $b} {return y}; return n}
        jf_vi       {a num}                  {if {$a >= 3} {return y}; return n}
        jf_vi       {a int}                  {if {$a == 0} {return y}; return n}
        append      {s str t str}            {append s $t}
        append      {s str t str u str}      {append s $t $u; return $s}
        str_eq_jump {s str}                  {switch -- $s {a {return 1} b {return 2} default {return 0}}}
        str_eq_jump {s str}                  {switch -glob -- $s {a* {return 1} *b {return 2} default {return 0}}}
        str_eq_jump {s key}                  {switch -- $s {a {return 1} b {return 2} c {return 3} d {return 4} {a b} {return 5} default {return 0}}}
        lassign     {l list}                 {set r [lassign $l p q]; list $p $q $r}
        lassign_drop {l list}                {lassign $l p q; list $p $q}
        list_shimmer {l list k idx}          {lindex $l $k}
        lmap_add    {l list}                 {lmap x $l {string length $x}}
        store_elem  {k key v str}            {set a($k) $v}
        load_elem   {k key v str}            {set a($k) $v; return $a($k)}
        load_elem   {k key}                  {set a(a) 1; return $a($k)}
        var_exists  {}                       {info exists x}
        var_exists  {a str}                  {info exists a}
        mathfunc    {a num}                  {expr {abs($a)}}
        mathfunc    {a num}                  {expr {int($a)}}
        mathfunc    {a num}                  {expr {double($a)}}
        mathfunc    {a num}                  {expr {round($a)}}
        mathfunc    {a num b num}            {expr {max($a, $b)}}
        mathfunc    {a num b num}            {expr {fmod($a, $b)}}
        mathfunc    {a num}                  {expr {isqrt($a)}}
        foreach_init_lists {l list m list}   {set s {}; foreach x $l y $m {append s <$x,$y>}; return $s}
        foreach_next_lists {l list m list}   {lmap x $l y $m {list $x $y}}
        lindex_multi {l list i idx j idx}    {lindex [list $l $l] $i $j}
        lindex_slots {l list i idx j idx}    {lindex $l $i $j}
        guard_n     {c bool}                 {while {$c} {return y}; return n}
        invoke      {a str}                  {string toupper $a}
        eval_cmd    {l list}                 {list {*}$l}
        dict_update {d dict k key}           {dict incr d $k}
        dict_update_drop {d dict k key}      {dict set d $k 1; return $d}
        lset        {l list i idx v str}     {lset l $i $v}
        lset_drop   {l list i idx v str}     {lset l $i $v; return $l}
        lsplice     {l list}                 {set l [lreplace $l 0 0 x]}
        lsplice_drop {l list}                {set l [linsert $l 1 y]; return $l}
        global_link {}                       {global zspec_g; info exists zspec_g}
        word        {a str}                  {set ::zspec_a $a; list "x$::zspec_a"}
        node        {a num b num}            {expr {"$a" + "$b"}}
    }
}

# ---- The builtins of the step rules ----

proc zsr::nameOf {s} {lindex $::zsv::C(names) $s}

proc zsv::f_read {s} {
    if {[info exists ::zsr::arr($s)]} {error "can't read \"[zsr::nameOf $s]\": variable is array"}
    if {![info exists ::zsr::slot($s)]} {error "can't read \"[zsr::nameOf $s]\": no such variable"}
    return $::zsr::slot($s)
}
proc zsv::f_read_or {s d} {
    if {[info exists ::zsr::slot($s)]} {return $::zsr::slot($s)}
    if {[info exists ::zsr::arr($s)]} {error "can't read \"[zsr::nameOf $s]\": variable is array"}
    return $d
}
proc zsv::f_exists01 {s} {expr {[info exists ::zsr::slot($s)] || [info exists ::zsr::arr($s)]}}
proc zsv::f_read_elem {s k} {
    set n "[zsr::nameOf $s]($k)"
    if {[info exists ::zsr::slot($s)]} {error "can't read \"$n\": variable isn't array"}
    if {![info exists ::zsr::arr($s)]} {error "can't read \"$n\": no such variable"}
    if {![dict exists $::zsr::arr($s) $k]} {error "can't read \"$n\": no such element in array"}
    dict get $::zsr::arr($s) $k
}
proc zsv::f_write {s v} {
    if {[info exists ::zsr::arr($s)]} {error "can't set \"[zsr::nameOf $s]\": variable is array"}
    set ::zsr::slot($s) $v
}
proc zsv::f_write_elem {s k v} {
    if {[info exists ::zsr::slot($s)]} {error "can't set \"[zsr::nameOf $s]($k)\": variable isn't array"}
    if {![info exists ::zsr::arr($s)]} {set ::zsr::arr($s) {}}
    dict set ::zsr::arr($s) $k $v
    return $v
}
proc zsv::f_assign {t l} {
    set items [lrange $l 0 end]
    set k 0
    foreach s $t {
        f_write $s [lindex $items $k]
        incr k
    }
}
proc zsv::f_assign_from {t l at} {
    set k 0
    foreach s $t {
        f_write $s [lindex $l [expr {$at + $k}]]
        incr k
    }
}
proc zsv::f_assign_pass {t lists pass} {
    set at 1
    foreach l $lists {
        set nv [lindex $t $at]
        set j 0
        foreach s [lrange $t $at+1 $at+$nv] {
            f_write $s [lindex $l [expr {$pass * $nv + $j}]]
            incr j
        }
        incr at [expr {1 + $nv}]
    }
}
proc zsv::f_pass_left {t lists pass} {
    set at 1
    foreach l $lists {
        set nv [lindex $t $at]
        if {$pass * $nv < [llength $l]} {return 1}
        incr at [expr {1 + $nv}]
    }
    return 0
}
# The units of the data of a value operation: an operation on a big
# integer uses units for its size (bigint.charge). The stepper runs the
# operation of the host under `info cmdcount` and adds the units above
# those of an operation that uses none: `+` of 1 and 1, `-` of 1, or
# `abs` of 1.
proc zsr::metered {small script} {
    # The script runs with the small values once to fill each cache,
    # then the two runs are measured in the same way.
    catch {uplevel 1 $small} r opts
    set u0 [info cmdcount]
    catch {uplevel 1 $small} r opts
    set base [expr {[info cmdcount] - $u0}]
    set u0 [info cmdcount]
    catch {uplevel 1 $script} r opts
    set extra [expr {[info cmdcount] - $u0 - $base}]
    if {$extra > 0} {incr ::zsr::units $extra}
    return -options $opts $r
}
proc zsv::f_truthy {v} {zsr::metered {zsr::truthyOf 1} {zsr::truthyOf $v}}
proc zsv::f_bool01 {v} {zsr::metered {zsr::truthyOf 1} {zsr::truthyOf $v}}
namespace eval zsv {
    variable binSym {pow ** mul * div / mod % add + sub - shl << shr >> lt < gt > le <= ge >= eq == ne !=
        streq eq strne ne strlt lt strgt gt strle le strge ge in in ni ni bitand & bitxor ^ bitor | land && lor ||}
    variable unSym {neg - pos + not ! bitnot ~}
}
proc zsv::f_binop {x v1 v2} {
    set sym [dict get $::zsv::binSym [lindex $::zsv::binops $x]]
    zsr::metered {zsr::binOf + 1 1} {zsr::binOf $sym $v1 $v2}
}
proc zsv::f_unop {x v} {
    set sym [dict get $::zsv::unSym [lindex $::zsv::unops $x]]
    zsr::metered {zsr::unOf - 1} {zsr::unOf $sym $v}
}
proc zsv::f_number_form {v} {zsr::metered {zsr::nfOf 1} {zsr::nfOf $v}}
proc zsv::f_mathfunc {x vs} {
    set f ::tcl::mathfunc::[lindex $::zsv::funcs $x]
    zsr::metered {::tcl::mathfunc::abs 1} {$f {*}$vs}
}
proc zsv::f_join {vs} {join $vs ""}
proc zsv::f_incr {v n} {zsr::metered {zsr::incrOf 1 1} {zsr::incrOf $v $n}}
proc zsr::truthyOf {v} {expr {$v ? 1 : 0}}
proc zsr::binOf {sym v1 v2} {expr "\$v1 $sym \$v2"}
proc zsr::unOf {sym v} {expr "$sym\$v"}
proc zsr::nfOf {v} {expr {$v}}
proc zsr::incrOf {v n} {incr v $n}
proc zsv::f_signed32 {b} {expr {$b >= 2147483648 ? $b - 4294967296 : $b}}
proc zsv::f_list_append {l items} {lappend l {*}$items}
proc zsv::f_items {v} {lrange $v 0 end}
proc zsv::f_list_of {v} {lrange $v 0 end}
proc zsv::f_dict_pairs {v} {
    set out {}
    dict for {k w} $v {lappend out $k $w}
    return $out
}
proc zsv::f_lists_of_values {vs} {lmap v $vs {lrange $v 0 end}}
proc zsv::f_list_tail {l n} {lrange $l $n end}
proc zsv::f_llength {l} {llength $l}
proc zsv::f_lindex {l k} {lindex $l $k}
proc zsv::f_lindex_path {vs} {lindex {*}$vs}
proc zsv::f_table_values {t} {
    set out {}
    foreach e $t {
        if {$e & 0x80000000} {
            lappend out [lindex $::zsv::C(lits) [expr {$e & 0x7fffffff}] 1]
        } else {
            lappend out [f_read $e]
        }
    }
    return $out
}
proc zsv::f_lrange {l f t} {lrange $l $f $t}
proc zsv::f_string_length {s} {string length $s}
proc zsv::f_string_index {s k} {string index $s $k}
proc zsv::f_dict_get {d k} {dict get $d $k}
proc zsv::f_dict_exists {d k} {dict exists $d $k}
proc zsv::f_dict_size {d} {dict size $d}
proc zsv::f_glob {p s} {string match $p $s}
proc zsv::f_streq {a b} {expr {$a eq $b}}
proc zsv::f_int {v} {return $v}
proc zsv::f_epoch_changed {} {return 0}

# Runs the code in C with the arguments. Gives {CODE VALUE UNITS} or
# {general TEXT}.
proc zsr::run {argv} {
    variable stack {}
    variable units 0
    variable result ""
    variable slot
    variable arr
    array unset slot
    array unset arr
    set k 0
    foreach v $argv {set slot($k) $v; incr k}
    set pc 0
    for {set n 0} {$n < 100000} {incr n} {
        lassign [lindex $::zsv::C(ins) $pc] op x a b c
        variable next [expr {$pc + 1}]
        if {[catch {::zsv::step_$op $pc $x $a $b $c} msg opts]} {
            if {[dict get $opts -errorcode] eq {ZSPEC GENERAL}} {return [list general "$op: $msg"]}
            return [list 1 $msg $units]
        }
        if {$next < 0} {return [list 0 $result $units]}
        set pc $next
    }
    return [list general "more than 100000 steps"]
}

# ---- The cases ----

# The arguments of a template: the edge values of the first domain, each
# with values of the other domains in turn, at most 80 tuples.
proc zsr::tuples {params} {
    variable domains
    set doms {}
    foreach {p d} $params {lappend doms [dict get $domains $d]}
    if {![llength $doms]} {return {{}}}
    set out {}
    set rows [lindex $doms 0]
    set k 0
    foreach v0 [lindex $doms 0] {
        foreach shift {0 1 3} {
            set t [list $v0]
            set j 1
            foreach d [lrange $doms 1 end] {
                lappend t [lindex $d [expr {($k + $shift * $j) % [llength $d]}]]
                incr j
            }
            lappend out $t
            if {[llength $doms] == 1} break
        }
        incr k
    }
    lrange [lsort -unique $out] 0 79
}

# The internal forms of a value: {s V} the text, {i V} the number of
# `expr`, {l V} the list of `lrange`.
proc zsr::forms {v} {
    set out [list [list s $v]]
    if {[string is double -strict $v] || [string is wide -strict $v]} {
        if {![catch {expr {$v}}]} {lappend out [list i $v]}
    }
    if {![catch {llength $v}] && [string length $v] > 0} {lappend out [list l $v]}
    return $out
}

# The harness of one template: the proc and a run of each case.
proc zsr::harness {params body tuples} {
    set names {}
    foreach {p d} $params {lappend names $p}
    set s "proc t [list $names] [list $body]\n"
    append s {
proc mk {spec} {
    lmap kv $spec {
        lassign $kv k v
        switch $k {s {set v} i {expr {$v}} l {lrange $v 0 end}}
    }
}
foreach spec $::cases {
    set argv [mk $spec]
    set u0 [info cmdcount]
    set c [catch {t {*}$argv} r]
    set u [expr {[info cmdcount] - $u0}]
    puts [string map {\\ \\\\ \n \\n} [list $c $r $u]]
}
}
    set cases {}
    foreach t $tuples {
        # Each value of the tuple in each of its forms, the first value
        # first.
        set specs {{}}
        foreach v $t {
            set next {}
            foreach sp $specs {
                foreach f [forms $v] {lappend next [linsert $sp end $f]}
            }
            set specs [lrange $next 0 5]
        }
        lappend cases {*}$specs
    }
    return [list "set ::cases [list $cases]\n$s" $cases]
}

proc zsr::runZtcl {ztcl flags script} {
    set f [file join $::zsr::tmp case.tcl]
    set ch [open $f w]
    puts $ch $script
    close $ch
    set out [exec $ztcl {*}$flags $f 2>@1]
    lmap line [split [string trimright $out \n] \n] {string map {\\n \n \\\\ \\} $line}
}

proc zsr::main {argv} {
    variable cases
    variable tmp
    set ztcl [file join $::zsv::root zig-out bin ztcl]
    set only {}
    set tmp [file join $::zsv::root zig-out spec-step]
    for {set k 0} {$k < [llength $argv]} {incr k} {
        set a [lindex $argv $k]
        switch -- $a {
            -ztcl {set ztcl [lindex $argv [incr k]]}
            -keep {set tmp [lindex $argv [incr k]]}
            default {lappend only $a}
        }
    }
    file mkdir $tmp
    zsv::setup
    namespace eval :: [zsgen::stepper $::zsv::decls]
    package require ztcl::disasm
    # The calibration: the units of the call around a body of one guard.
    set calib [runZtcl $ztcl --no-jit [lindex [harness {} {return 1} {{}}] 0]]
    set callUnits [expr {[lindex $calib 0 2] - 1}]
    set total 0
    set diffs 0
    set ref 0
    set covered {}
    set missing {}
    foreach {op params body} $cases {
        if {[llength $only] && $op ni $only} continue
        set names {}
        foreach {p d} $params {lappend names $p}
        proc ::t $names $body
        set raw [ztcl::disasm raw proc ::t]
        set have [lsort -unique [lmap i [dict get $raw ins] {lindex $i 0}]]
        if {$op ni $have} {
            lappend missing "$op: [list $body] compiles to $have"
            continue
        }
        lappend covered $op
        lassign [harness $params $body [tuples $params]] script specs
        set r1 [runZtcl $ztcl --no-jit $script]
        set r2 [runZtcl $ztcl {--jit-threshold 0 --no-jit-tier2} $script]
        set r3 [runZtcl $ztcl {--jit-threshold 0 --jit-tier2-count 2} $script]
        zsv::loadCode $raw
        foreach spec $specs a $r1 b $r2 b2 $r3 {
            incr total
            set argv [lmap kv $spec {
                lassign $kv k v
                switch $k {s {set v} i {expr {$v}} l {lrange $v 0 end}}
            }]
            set c [zsr::run $argv]
            set why {}
            if {$a ne $b} {lappend why "interp and JIT tier 1 differ"}
            if {$a ne $b2} {lappend why "interp and JIT tier 2 differ"}
            if {[lindex $c 0] ne "general"} {
                incr ref
                lassign $a ac ar au
                lassign $c cc cr cu
                if {$ac ne $cc || $ar ne $cr} {
                    lappend why "the step rules give [list $cc $cr]"
                } elseif {$au - $cu != $callUnits} {
                    lappend why "units: interp [expr {$au - $callUnits}], step rules $cu"
                }
            }
            if {[llength $why]} {
                incr diffs
                puts "$op [list $body] args [list $spec]"
                puts "    interp [list $a]"
                if {$a ne $b} {puts "    jit 1  [list $b]"}
                if {$a ne $b2} {puts "    jit 2  [list $b2]"}
                puts "    [join $why {; }]"
            }
        }
    }
    foreach m $missing {puts "no case: $m"}
    set ops [zs::opsOf [file join $::zsv::root src vm.zig]]
    set none {}
    foreach o $ops {if {$o ni $covered} {lappend none $o}}
    puts "cases $total, run by the step rules $ref, differences $diffs, instructions with a case [llength [lsort -unique $covered]] of [llength $ops]"
    if {[llength $none]} {puts "instructions with no case: $none"}
}

if {[info exists argv0] && [file tail $argv0] eq "step.tcl"} {zsr::main $argv}
