# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares the core commands of ztcl with tclsh on generated scripts, for
# wrong results with no error (#1232, the class of #1230).
#
#   ztcl --allow file,channels,exec --tclsh tools/suite/diff-tclsh.tcl -r RUNNER
#        ?-t TCLSH? ?-n COUNT? ?-s SEED? ?-c CASES? ?-k DIR?
#        ?--tcl 8.6|9.1? ?--aot? ?--only SEED? ?--print? ?--thread auto|on|off?
#
# The tool runs in tclsh 8.6 and in ztcl. It needs `timeout` of coreutils
# on the PATH to stop a script that does not end (it runs with no limit
# when it is not there).
#
# A grammar makes each script from a seed, so a run repeats. The random
# numbers come from a generator in this file (a 48-bit linear congruential
# generator), so the scripts are the same in each `ztcl` program. A script has
# CASES cases. Each case is one command with a compiled form or a fast
# path (lassign, lmap, foreach, lindex, lset, lappend, lrange, linsert,
# lreplace, lsort, lsearch, dict, string, expr, incr, append, set, if,
# while, for, switch, catch, try, return, upvar, uplevel, namespace eval,
# apply), with arguments that are nested commands, on each pass of a loop
# (foreach, for, or while) over values that change their type between
# passes. The case runs at the top level, in a proc (called three times),
# in a lambda, in a coroutine, or in a namespace eval. A case can share
# the value of the loop variable, put a write trace on it, or run its
# command in a catch. Each case prints one line: its id and the results
# of its passes. The contexts also have a proc that reads the values
# through upvar, and a body of uplevel 1 from a proc. The trace on the
# loop variable is an empty write trace, one that sets the
# value again as a string, or a read trace. Other cases are commands of
# dict, string, and expr, upvar and uplevel, a coroutine in the case,
# and traces of write, read, unset, and of an array.
#
# Laws of the manual pages are cases too (method 5 of
# docs/dev/fast-path-proofs.md): each sets r to 1 when its law holds,
# with nested commands in its list word. With a `ztcl` program that has
# --no-inline (#1249), the plain path of the bytecode is a fourth mode.
#
# When tclsh has the package Thread (--thread auto, the default), the
# script makes a thread ::th, and cases send scripts to it with
# thread::send (sync, -async with vwait, with a variable, an error, a
# return, and to the own thread), or run their whole body in it. The
# runner gets --allow thread,event.
#
# The script runs in tclsh (the reference) and in the `ztcl` program in three
# modes: --no-jit, --jit-threshold 0, and the default threshold. --aot
# adds a program of `ztcl build --aot` (the `ztcl` program must be a build of
# `zig build -Daot-region`). The stdout and the exit code of each mode
# must equal those of tclsh, and the compute units and the memory count
# of `--report` must be equal in each mode of the `ztcl` program (rule 10).
#
# Each case that differs is run alone, and the reducer makes it smaller:
# it tries the top level, foreach, no trace, no share, no catch, fewer
# passes, and the simplest argument of each slot, and keeps each change
# that keeps the difference. The tool prints each smallest case with the
# outputs, keeps it in DIR (-k), and exits with 1 when a case differs.

# The values of the passes: lists, strings, numbers, and dicts, so the
# type of the loop variable changes between passes. Then the arguments of
# each kind, from the simplest ($v is the value of the pass), the command
# of each case (a script that sets r; {K} is an argument of kind K), the
# laws of the manual pages (each sets r to 1 when its law holds; a law
# that gives 0 in tclsh is a fault of the law, and the tool reports it),
# the cases of thread::send (with --thread; ::th is a thread of the
# script), and the traces on the loop variable: none, an empty write
# trace, a write trace that sets the value again as a string, and a read
# trace.
set VALUES {
    {a b}
    {c d}
    {1 2 3}
    {x}
    {}
    {{p q} r}
    {10}
    {-3}
    {k1 v1 k2 v2}
    {a\ b}
    {0x10}
    {3.5}
    {b a c}
    {7 7}
    {{} {}}
    {abc def ghi}
    {-1 0 1}
}
set ARGS [dict create]
dict set ARGS L {
    {$v}
    {[lmap e $v {string map {a z} $e}]}
    {[lrange $v 0 end]}
    {[list {*}$v]}
    {[lsort $v]}
    {[split [join $v ,] ,]}
    {[lreverse $v]}
    {[concat $v x]}
    {[lmap e $v {set e}]}
    {[string trim " $v "]}
    {[if {[llength $v] > 1} {lrange $v 1 end} else {list $v}]}
    {[lmap e $v {if {$e eq {a}} continue; set e}]}
    {[foreach e $v {}]}
    {[lrange [lsort [lrange $v 0 end]] 0 end]}
    {[dict keys [dict create {*}[lrange [concat $v $v] 0 1]]]}
    {[lreplace [linsert $v 0 [lindex $v end]] end end]}
    {[lsearch -all -inline [lrange $v 0 end] *]}
    {[split [string trim [join $v { }]] { }]}
    {[apply {x {lrange $x 0 end}} [lrange $v 0 end]]}
    {[switch -- [llength $v] 1 {list one} default {lrange $v 0 1}]}
    {[lassign [lrange $v 0 end] x]}
    {[set t [lrange [lsort $v] 0 end]]}
    {[if {[catch {lindex $v 0}]} {list E} else {lrange $v 0 end}]}
}
dict set ARGS S {
    {$v}
    {[lindex $v 0]}
    {[string toupper $v]}
    {[string range $v 0 2]}
    {[join $v -]}
    {[format %s $v]}
    {"<$v>"}
    {[string map {a b} $v]}
    {[set v]}
    {[lindex [lmap e $v {string length $e}] end]}
    {[string range [string toupper [lindex $v 0]] 0 [llength $v]]}
    {[dict get [dict create k [lindex $v 0]] k]}
    {[string map [list a [lindex $v end]] [join $v]]}
    {[lindex [lrange [lsort $v] 0 end] end]}
    {[expr {[llength [lrange $v 0 end]] > 1 ? [lindex $v 1] : [string length $v]}]}
    {[set t [string cat [lindex $v 0] [incr ::cnt]]]}
    {[catch {lindex $v 0}]}
    {[switch -glob -- [lindex $v 0] *a* {string cat A} default {string cat [lindex $v end]}]}
}
dict set ARGS I {
    {0}
    {1}
    {[llength $v]}
    {[expr {[llength $v] - 1}]}
    {[string length $v]}
    {[expr {[llength $v] % 2}]}
    {[lindex {2 0 1} [llength $v]]}
    {[llength [lrange [lsort $v] 0 end]]}
    {[string length [lindex [lrange $v 0 end] 0]]}
    {[expr {[llength $v] + [string length [lindex $v 0]]}]}
    {[dict size [dict create k [llength $v]]]}
}
dict set ARGS X {
    {0}
    {1}
    {end}
    {end-1}
    {[llength $v]}
    {[expr {[llength $v] - 1}]}
}
dict set ARGS D {
    {{k 1 n 2}}
    {[dict create k [lindex $v 0] n [llength $v]]}
    {[dict create {*}[lrange [concat $v $v] 0 1]]}
    {[dict merge {k 0} [dict create n $v]]}
}
set CMDS {
    {lassign {L} p q; set r [list $p $q]}
    {set r [lassign {L} p]; lappend r $p}
    {set r [lmap e {L} {string cat $e {S}}]}
    {set r [lmap {a b} {L} {list $b $a}]}
    {set r {}; foreach e {L} {lappend r $e}}
    {set r {}; foreach {a b} {L} {lappend r $b}}
    {set r [lindex {L} {X}]}
    {set r [lindex {L} {I} 0]}
    {set t {L}; lset t {X} {S}; set r $t}
    {set t {L}; lappend t {S} {S}; set r $t}
    {set r [lrange {L} {X} end]}
    {set r [linsert {L} {X} {S}]}
    {set r [lreplace {L} 0 {I} {S}]}
    {set r [lsort -decreasing {L}]}
    {set r [lsort -unique {L}]}
    {set r [lsearch {L} {S}]}
    {set r [lsearch -all -inline {L} *a*]}
    {set r [dict get [dict create {*}{L} k z] k]}
    {set d {D}; dict set d k {S}; set r $d}
    {set r [dict exists {D} k]}
    {set r [list [dict keys {D}] [dict values {D}] [dict size {D}]]}
    {set d {D}; dict lappend d n {S}; set r $d}
    {set d {D}; dict incr d n {I}; set r $d}
    {set d {D}; dict append d k {S}; set r $d}
    {set d {D}; dict unset d k; set r $d}
    {set r [dict replace {D} k {S}]}
    {set r [dict remove {D} n]}
    {set r [dict merge {D} [dict create n {S}]]}
    {set r [dict map {a b} {D} {string cat $b {S}}]}
    {set r [dict filter {D} key k*]}
    {set r {}; dict for {a b} {D} {lappend r $a}}
    {set d {D}; dict with d {set k {S}}; set r $d}
    {set d {D}; dict update d k x {set x {S}}; set r $d}
    {set r [string length {S}]}
    {set r [string index {S} {X}]}
    {set r [string range {S} {I} end]}
    {set r [string map [list a {S}] {S}]}
    {set r [string first a {S}]}
    {set r [string last a {S}]}
    {set r [string repeat {S} 2]}
    {set r [string reverse {S}]}
    {set r [string equal {S} {S}]}
    {set r [string compare {S} {S}]}
    {set r [string match *a* {S}]}
    {set r [string is integer -strict {S}]}
    {set r [string cat {S} {S}]}
    {set r [string replace {S} 0 {I} Z]}
    {set r [string totitle {S}]}
    {set r [string trimleft {S} a]}
    {set r [string tolower [string toupper {S}]]}
    {set r [expr {[string length {S}] * {I}}]}
    {set r [expr {[llength {L}] > 1 ? {S} : {I}}]}
    {set r [expr {{I} + [llength {L}]}]}
    {set t {I}; incr t {I}; set r $t}
    {set t {S}; append t {S} {S}; set r $t}
    {set r [set t {L}]}
    {if {[llength {L}] > 1} {set r A} else {set r B}}
    {set r {}; set i 0; while {$i < [llength {L}]} {lappend r $i; incr i}}
    {set r {}; for {set i 0} {$i < [llength {L}]} {incr i} {lappend r [lindex {L} $i]}}
    {switch -- {S} {a {set r A} {a b} {set r AB} default {set r D}}}
    {switch -glob -- {S} {*a* {set r A} default {set r D}}}
    {set r [list [catch {lindex {L} {X}} m] $m]}
    {try {set r [lindex {L} {X}]} on error m {set r E}}
    {set r [apply {{x} {return [lindex $x 0]}} {L}]}
    {set r [apply {{n} {upvar 1 $n y; return [llength $y]}} v]}
    {set r [apply {{} {uplevel 1 {llength $v}}}]}
    {set r [namespace eval ::dt {set q {S}}]}
    {namespace eval ::nl {upvar 0 ::nl::q y}; set ::y G; set r [namespace eval ::nl {set y {S}; list $y [set ::nl::q]}]; lappend r $::y}
    {namespace eval ::nm {}; namespace eval ::nu {namespace upvar ::nm w z}; set ::z G; set r [namespace eval ::nu {set z {S}}]; lappend r $::z [set ::nm::w]}
    {set ::vv G; set r [namespace eval ::nv {variable vv; set vv {S}}]; lappend r $::vv}
    {if {![llength [info commands ::lo]]} {oo::object create ::lo; oo::objdefine ::lo export variable}; namespace eval ::no1 {::lo variable x; set x {S}}; set ::x G; set r [namespace eval ::no2 {::lo variable x; set x}]}
    {set r [apply {{a b} {list $b $a}} {S} {L}]}
    {set r [dict get {D}]}
    {set d [dict create]; foreach e {L} {dict incr d $e}; set r $d}
    {set d {D}; dict for {a b} $d {dict set d $a [string cat $b {S}]}; set r $d}
    {set r [dict filter {D} script {a b} {string match *1* $b}]}
    {set r [lsort [dict keys [dict merge {D} {D}]]]}
    {set d {D}; dict set d k n {S}; set r $d}
    {set d {D}; set r [dict exists $d k n]; dict unset d k; lappend r $d}
    {set d {D}; dict update d k x n y {set x [list $y {S}]}; set r $d}
    {set r [dict map {a b} {L} {list $b}]}
    {set r [string first {S} {S} {I}]}
    {set r [string is list {S}]}
    {set r [string is double -strict {S}]}
    {set r [string trim {S} { -}]}
    {set r [format {%s:%d} {S} {I}]}
    {set r [scan {S} %d]}
    {set r [string wordend {S} {I}]}
    {set r [string range {S} end-{I} end]}
    {set r [string is alpha {S}]}
    {set r [string compare -nocase {S} {S}]}
    {set r [string map -nocase {A x} {S}]}
    {set r [string index {S} end-{I}]}
    {set r [expr {{I} / max(1, [llength {L}])}]}
    {set r [expr {{I} ** 2 - {I}}]}
    {set r [expr {{S} eq {S}}]}
    {set r [expr {[lindex {L} 0] in {L}}]}
    {set r [expr {{I} & 3 | ({I} << 2)}]}
    {set r [expr {double({I}) / 4}]}
    {set r [expr {{S} < {S}}]}
    {set r [expr {int({I} * 1.5) % 3}]}
    {set r [expr {!{I} || [string length {S}]}]}
    {set r [expr {[llength {L}] ? [lindex {L} end] : {S}}]}
    {set t {I}; set r [expr {$t + $t}]; incr t; lappend r $t}
    {set r [expr {abs({I} - 5) + min({I}, 2)}]}
    {set r [apply {{n s} {upvar 1 $n y; lappend y $s; llength $y}} v {S}]}
    {set w {L}; set r [apply {{} {upvar 1 w y; set y [lreverse $y]; return}}]; lappend r $w}
    {set r [apply {{} {uplevel 1 {set u {S}}; uplevel 1 {string length $u}}}]}
    {set r [apply {{s} {upvar #0 ::g y; set y $s}} {S}]; lappend r $::g}
    {set r [apply {{} {apply {{} {uplevel 2 {llength $v}}}}}]}
    {set w {D}; set r [apply {{s} {upvar 1 w y; dict set y k $s; dict get $y k}} {S}]}
    {set r [coroutine cc[incr ::cn] apply {{x} {yield [llength $x]; lindex $x 0}} {L}]; lappend r [cc$::cn]}
    {set r [list [coroutine cc[incr ::cn] apply {{x} {foreach e $x {yield $e}; return E}} {L}]]; while {[info commands cc$::cn] ne {}} {lappend r [cc$::cn]}}
    {set r [coroutine cc[incr ::cn] apply {{s} {set a [yield 1]; string cat $a $s}} {S}]; lappend r [cc$::cn {S}]}
    {set t {L}; trace add variable t write {apply {{a b c} {upvar 1 $a x; set x [string cat $x]}}}; lappend t {S}; set r $t}
    {set t {S}; trace add variable t read {apply {{a b c} {upvar 1 $a x; append x !}}}; set r [string length $t]}
    {set t {I}; trace add variable t write {apply {{a b c} {upvar 1 $a x; set x [expr {$x * 2}]}}}; incr t; set r $t}
    {array set ar {}; set ::tw {}; trace add variable ar write {apply {{a b c} {lappend ::tw $b}}}; set ar(x) {S}; set ar(y) 1; set r [list $::tw [lsort [array names ar]]]; unset ar}
    {set t {L}; set ::tu {}; trace add variable t unset {apply {{a b c} {set ::tu U}}}; unset t; set r $::tu}
}
set LAWS {
    {set l {L}; set rest [lassign $l a b]; set r [expr {$a eq [lindex $l 0] && $b eq [lindex $l 1] && $rest eq [lrange $l 2 end]}]}
    {set l {L}; lassign $l a; set r [expr {$a eq [lindex $l 0]}]}
    {set l {L}; set r [expr {[lmap e $l {set e}] eq [lrange $l 0 end]}]}
    {set l {L}; set f {}; foreach e $l {lappend f [string length $e]}; set r [expr {$f eq [lmap e $l {string length $e}]}]}
    {set l {L}; set f {}; foreach {a b} $l {lappend f $b $a}; set r [expr {$f eq [concat {*}[lmap {a b} $l {list $b $a}]]}]}
    {set l {L}; set r [expr {[lreverse [lreverse $l]] eq [lrange $l 0 end]}]}
    {set l {L}; set r [expr {[lsort [lsort $l]] eq [lsort $l]}]}
    {set l {L}; set s {S}; if {[llength $l]} {lset l 0 $s; set r [expr {[lindex $l 0] eq $s}]} else {set r E}}
    {set l {L}; set s {S}; set r [expr {[lindex [linsert $l 0 $s] 0] eq $s}]}
    {set l {L}; set n [llength $l]; lappend l {S}; set r [expr {[llength $l] == $n + 1}]}
    {set l {L}; set r [expr {[llength [concat $l $l]] == 2 * [llength $l]}]}
    {set l {L}; set r [expr {[llength [lrange $l 0 end]] == [llength $l]}]}
    {set s {S}; set d {D}; dict set d q $s; set r [expr {[dict get $d q] eq $s}]}
    {set d {D}; dict unset d k; set r [expr {![dict exists $d k]}]}
    {set s {S}; set r [expr {[string range $s 0 1][string range $s 2 end] eq $s && [string reverse [string reverse $s]] eq $s}]}
}
set THREAD_CMDS {
    {set r [thread::send $::th [list lrange {L} 0 end]]}
    {set r [thread::send $::th [list llength {L}]]}
    {thread::send $::th [list set x {S}]; set r [thread::send $::th {set x}]}
    {set r [list [catch {thread::send $::th [list lindex {L} {X}]} m] $m]}
    {set r [list [catch {thread::send $::th {return z}} m] $m]}
    {set r [list [catch {thread::send $::th {error boom}} m] $m]}
    {set r [list [thread::send $::th [list string toupper {S}] sv] $sv]}
    {thread::send -async $::th [list string toupper {S}] ::ar1; vwait ::ar1; set r $::ar1}
    {set r [thread::send $::th [list dict get [dict create k {S}] k]]}
    {set r [thread::send [thread::id] [list lsort {L}]]}
}
set TRACES {
    {}
    {trace add variable v write {apply {{a b c} {}}}; }
    {trace add variable v write {apply {{a b c} {upvar 1 $a x; set x [string cat $x]}}}; }
    {trace add variable v read {apply {{a b c} {}}}; }
}

# The faults that have an issue: a case whose text matches is counted
# under its issue and not reduced.
set KNOWN {
    #1236 {\ystring replace\y}
    #1237 {\ynamespace eval\y}
}
# #1237: with --tcl 8.6, set in namespace eval writes a global that was
# unset: a case of the namespace context or with namespace eval.

set CONTEXTS {top proc lambda coroutine namespace upvar uplevel}
set LOOPS {foreach for while}
# --thread adds the thread cases and the context of a body that runs in
# the thread ::th.
set THREAD 0

# The random numbers: a 48-bit linear congruential generator.
set rngState 0
proc rngSeed {seed} {
    set ::rngState [expr {(($seed * 0x5DEECE66D) ^ 0x5DEECE66D) & 0xFFFFFFFFFFFF}]
}
proc rngNext {} {
    set ::rngState [expr {($::rngState * 0x5DEECE66D + 0xB) & 0xFFFFFFFFFFFF}]
    return [expr {$::rngState >> 17}]
}
# An integer in 0..n-1.
proc rngRange {n} {
    expr {[rngNext] % $n}
}
proc rngChoice {l} {
    lindex $l [rngRange [llength $l]]
}
proc rngFloat {} {
    expr {[rngNext] / double(0x80000000)}
}

# A case is a dict with the keys cmd, slots, context, loop, trace, share,
# guard, and vals.
proc kinds {cmd} {
    set out {}
    foreach {- k} [regexp -all -inline {\{([LSIXD])\}} $cmd] {lappend out $k}
    return $out
}

proc genCase {} {
    global CMDS LAWS THREAD_CMDS THREAD CONTEXTS LOOPS VALUES ARGS TRACES
    set pool [concat $CMDS $LAWS]
    if {$THREAD} {set pool [concat $pool $THREAD_CMDS]}
    set cmd [rngChoice $pool]
    set slots {}
    foreach k [kinds $cmd] {lappend slots [rngRange [llength [dict get $ARGS $k]]]}
    set vals {}
    set n [expr {2 + [rngRange 3]}]
    for {set i 0} {$i < $n} {incr i} {lappend vals [rngChoice $VALUES]}
    set contexts $CONTEXTS
    if {$THREAD} {lappend contexts thread}
    set context [rngChoice $contexts]
    # A body in the thread has no ::th of its own.
    if {$context eq "thread" && [string first ::th $cmd] >= 0} {set context top}
    set trace 0
    if {[rngFloat] < 0.3} {set trace [expr {1 + [rngRange [expr {[llength $TRACES] - 1}]]}]}
    set loop [rngChoice $LOOPS]
    set share [expr {[rngFloat] < 0.3}]
    set guard [expr {[rngFloat] < 0.6}]
    return [dict create cmd $cmd slots $slots context $context loop $loop \
        trace $trace share $share guard $guard vals $vals]
}

proc tclList {items} {
    set out {}
    foreach x $items {lappend out "\{$x\}"}
    join $out " "
}

proc render {c cid} {
    global ARGS TRACES
    set cmd [dict get $c cmd]
    set slots [dict get $c slots]
    set i 0
    set text ""
    while {[regexp -indices {\{([LSIXD])\}} $cmd m g]} {
        lassign $m a b
        lassign $g ga gb
        append text [string range $cmd 0 $a-1]
        append text [lindex [dict get $ARGS [string range $cmd $ga $gb]] [lindex $slots $i]]
        incr i
        set cmd [string range $cmd $b+1 end]
    }
    append text $cmd
    set body $text
    if {[dict get $c share]} {set body "set keep \$v; $body"}
    if {[dict get $c guard]} {set body "if {\[catch {$body}\]} {set r E}"}
    append body "; lappend out \[list \$r\]"
    switch [dict get $c loop] {
        foreach {set loop "foreach v \$vals {$body}"}
        for {set loop "for {set j 0} {\$j < \[llength \$vals\]} {incr j} {set v \[lindex \$vals \$j\]; $body}"}
        default {set loop "set j 0; while {\$j < \[llength \$vals\]} {set v \[lindex \$vals \$j\]; incr j; $body}"}
    }
    set pre "set out {}; "
    if {[dict get $c trace]} {append pre "set v {}; " [lindex $TRACES [dict get $c trace]]}
    set code $pre$loop
    set vals "\{[tclList [dict get $c vals]]\}"
    set tmpl [dict get {
        top {set vals @V@; @C@; puts "@I@ $out"; unset -nocomplain v out r vals
}
        proc {proc p@I@ {vals} {@C@; return $out}
puts "@I@ [p@I@ @V@] [p@I@ @V@] [p@I@ @V@]"
}
        lambda {puts "@I@ [apply {{vals} {@C@; return $out}} @V@]"
}
        coroutine {proc q@I@ {vals} {yield; @C@; return $out}
coroutine co@I@ q@I@ @V@
puts "@I@ [co@I@]"
}
        upvar {proc p@I@ {name} {upvar 1 $name vals; @C@; return $out}
set vals@I@ @V@; puts "@I@ [p@I@ vals@I@]"
}
        uplevel {proc u@I@ {} {uplevel 1 {@C@}}
proc p@I@ {vals} {u@I@; return $out}
puts "@I@ [p@I@ @V@] [p@I@ @V@]"
}
        thread {puts "@I@ [thread::send $::th {set ::cn 0; set vals @V@; @C@; set out}]"
}
        namespace {namespace eval ::n@I@ {variable vals @V@; @C@; puts "@I@ $out"}
}
    } [dict get $c context]]
    return [string map [list @C@ $code @V@ $vals @I@ $cid] $tmpl]
}

proc genScript {seed count} {
    rngSeed $seed
    set cases {}
    for {set i 0} {$i < $count} {incr i} {lappend cases [genCase]}
    # A case with no catch can end the script, so those cases come last.
    set guarded {}
    set open {}
    foreach c $cases {
        if {[dict get $c guard]} {lappend guarded $c} else {lappend open $c}
    }
    return [concat $guarded $open]
}

proc scriptText {cases {ids {}}} {
    if {![llength $ids]} {
        set n 0
        foreach c $cases {lappend ids c$n; incr n}
    }
    set pre "set ::cn 0\n"
    if {$::THREAD} {append pre "package require Thread\nset ::th \[thread::create\]\n"}
    foreach c $cases id $ids {append pre [render $c $id]}
    return $pre
}

# Runs a command with a limit of 30 seconds. Gives {code stdout stderr}.
set timeoutCmd {}
proc run {cmd} {
    set err [file join $::work err.txt]
    set rc [catch {exec {*}$::timeoutCmd {*}$cmd 2> $err} out]
    set code 0
    if {$rc} {
        set code -1
        if {[lindex $::errorCode 0] eq "CHILDSTATUS"} {
            set code [lindex $::errorCode 2]
            regsub {\n?child process exited abnormally$} $out {} out
        }
    }
    set f [open $err rb]
    set e [read $f]
    close $f
    if {$code == 124 && $::timeoutCmd ne ""} {return [list timeout "" ""]}
    list $code [string map [list \r\n \n] $out] [string map [list \r\n \n] $e]
}

proc writeFile {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}

proc runnerInit {} {
    global A modes work
    set modes [list {no-jit --no-jit} {jit0 {--jit-threshold 0}} {jit {}}]
    # The plain path of method 1 (#1249), when the `ztcl` program has it.
    set probe [file join $work probe.tcl]
    writeFile $probe "puts ok\n"
    lassign [run [list [dict get $A runner] --no-inline $probe]] code out
    if {$code == 0 && [string trim $out] eq "ok"} {lappend modes {no-inline --no-inline}}
}

# The results of a script in each mode: a dict of the mode to {code out err}.
proc runAll {text} {
    global A modes work THREAD
    set path [file join $work t.tcl]
    writeFile $path $text
    set out [dict create tclsh [run [list [dict get $A tclsh] $path]]]
    set base [list [dict get $A runner] --tcl [dict get $A tcl] --report --gc off]
    if {$THREAD} {lappend base --allow thread,event}
    foreach m $modes {
        lassign $m name flags
        dict set out $name [run [concat $base $flags [list $path]]]
    }
    if {[dict get $A aot]} {
        set exe [file join $work t-aot]
        set b [run [list [dict get $A runner] build --aot --tcl [dict get $A tcl] -o $exe $path]]
        if {[lindex $b 0] == 0} {
            dict set out aot [run [list $exe]]
        } else {
            dict set out aot [list "build failed" [lindex $b 1] [lindex $b 2]]
        }
    }
    return $out
}

proc report {err} {
    if {[regexp {report compute=(\d+) mem=(\d+)} $err - a b]} {return "$a $b"}
    return none
}

# The lines of an output: a dict of the id of a case to the rest.
proc lineDict {out} {
    set d [dict create]
    foreach ln [split $out \n] {
        set i [string first " " $ln]
        if {$i < 0} {dict set d $ln ""} else {dict set d [string range $ln 0 $i-1] [string range $ln $i+1 end]}
    }
    return $d
}

proc dget {d k} {
    if {[dict exists $d $k]} {return [list 1 [dict get $d $k]]}
    return {0 {}}
}

proc addMode {fv key mode} {
    upvar 1 $fv found
    if {![dict exists $found $key]} {dict set found $key {}}
    if {$mode ni [dict get $found $key]} {dict lappend found $key $mode}
}

# The ids of the cases that differ, with the modes: a dict of the id to a
# list of modes ("exit" and "report" are ids too).
proc differences {out ids} {
    set ref [dict get $out tclsh]
    set refl [lineDict [lindex $ref 1]]
    set found [dict create]
    dict for {mode res} $out {
        if {$mode eq "tclsh"} continue
        set got [lineDict [lindex $res 1]]
        foreach cid $ids {
            lassign [dget $got $cid] gh gv
            lassign [dget $refl $cid] rh rv
            if {$gh != $rh || $gv ne $rv} {
                addMode found $cid $mode
                # A case with no line ended the script in one of the two
                # runs: the cases after it have no line there either.
                if {!$gh || !$rh} break
            }
        }
        if {[lindex $res 0] ne [lindex $ref 0] && ![dict size $found]} {
            addMode found exit $mode
        }
    }
    set reps {}
    dict for {m r} $out {
        if {$m in {tclsh aot no-inline}} continue
        dict set reps $m [report [lindex $r 2]]
    }
    set uniq {}
    foreach v [dict values $reps] {if {$v ni $uniq} {lappend uniq $v}}
    if {[llength $uniq] > 1} {
        foreach m [dict keys $reps] {addMode found report $m}
    }
    return $found
}

proc modesOf {d} {
    set all {}
    dict for {k v} $d {lappend all {*}$v}
    return $all
}

proc intersects {a b} {
    foreach x $a {if {$x in $b} {return 1}}
    return 0
}

# True when the case alone still differs in one of the modes.
proc still {c modes} {
    set out [runAll [scriptText [list $c] c0]]
    set d [differences $out c0]
    expr {[dict size $d] && [intersects [modesOf $d] $modes]}
}

proc reduce {c modes} {
    set tries 0
    set changed 1
    while {$changed && $tries < 200} {
        set changed 0
        set steps {}
        if {[dict get $c context] ne "top"} {lappend steps [dict replace $c context top]}
        if {[dict get $c loop] ne "foreach"} {lappend steps [dict replace $c loop foreach]}
        foreach f {trace share guard} {
            if {[dict get $c $f]} {lappend steps [dict replace $c $f 0]}
        }
        set vals [dict get $c vals]
        if {[llength $vals] > 1} {
            for {set i 0} {$i < [llength $vals]} {incr i} {
                lappend steps [dict replace $c vals [lreplace $vals $i $i]]
            }
        }
        set i 0
        foreach s [dict get $c slots] {
            for {set simpler 0} {$simpler < $s} {incr simpler} {
                lappend steps [dict replace $c slots [lreplace [dict get $c slots] $i $i $simpler]]
            }
            incr i
        }
        foreach st $steps {
            incr tries
            if {[still $st $modes]} {
                set c $st
                set changed 1
                break
            }
        }
    }
    return $c
}

proc known {text} {
    foreach {issue re} $::KNOWN {
        if {[regexp $re $text]} {return $issue}
    }
    return ""
}

# The fewest other cases of the script with which the target case still
# differs: a case that changes a state that the target reads.
proc reduceContext {cases target modes} {
    set keep {}
    for {set i 0} {$i < [llength $cases]} {incr i} {if {$i != $target} {lappend keep $i}}
    set changed 1
    while {$changed} {
        set changed 0
        foreach i $keep {
            set trial [lsearch -all -inline -not -exact $keep $i]
            set order [lsort -integer [concat $trial $target]]
            set sub {}
            set ids {}
            foreach j $order {lappend sub [lindex $cases $j]; lappend ids c$j}
            set out [runAll [scriptText $sub $ids]]
            set d [differences $out c$target]
            if {[dict size $d] && [intersects [modesOf $d] $modes]} {
                set keep $trial
                set changed 1
            }
        }
    }
    set order [lsort -integer [concat $keep $target]]
    set sub {}
    set ids {}
    foreach j $order {lappend sub [lindex $cases $j]; lappend ids c$j}
    return [scriptText $sub $ids]
}

proc compare {seeds} {
    global A modes LAWS THREAD
    set total 0
    set bad 0
    set seen {}
    set knownCount [dict create]
    foreach seed $seeds {
        set cases [genScript $seed [dict get $A cases]]
        set ids {}
        for {set i 0} {$i < [llength $cases]} {incr i} {lappend ids c$i}
        incr total [llength $cases]
        set out [runAll [scriptText $cases $ids]]
        set found [differences $out $ids]
        set refl [lineDict [lindex [dict get $out tclsh] 1]]
        set i 0
        foreach c $cases {
            set id [lindex $ids $i]
            if {[dict get $c cmd] in $LAWS} {
                lassign [dget $refl $id] h v
                if {$h && "0" in $v} {
                    incr bad
                    puts "seed $seed: the law of $id gives 0 in tclsh: [dict get $c cmd]"
                }
            }
            incr i
        }
        foreach cid [lsort [dict keys $found]] {
            set ms [lsort [dict get $found $cid]]
            if {$cid in {exit report}} {
                incr bad
                puts "seed $seed: $cid differs in [join $ms { }]"
                continue
            }
            set n [string range $cid 1 end]
            set c [lindex $cases $n]
            set issue [known [render $c c0]]
            if {$issue ne ""} {dict incr knownCount $issue; continue}
            if {![still $c $ms]} {
                set text [reduceContext $cases $n $ms]
                # A known fault can come from one of the other cases.
                set issue [known $text]
                if {$issue ne ""} {dict incr knownCount $issue; continue}
                incr bad
                puts "== seed $seed $cid ([join $ms { }]), with other cases"
                puts [string trimright $text]
                dict for {m r} [runAll $text] {
                    puts [format "  %-7s %s" $m [string range [string trim [lindex $r 1]] 0 299]]
                }
                continue
            }
            set small [reduce $c $ms]
            set text [scriptText [list $small] c0]
            set issue [known $text]
            if {$issue ne ""} {dict incr knownCount $issue; continue}
            if {$text in $seen} continue
            lappend seen $text
            incr bad
            puts "== seed $seed $cid ([join $ms { }])"
            puts [string trimright $text]
            dict for {m r} [runAll $text] {
                set o [string trim [lindex $r 1]]
                if {$o eq ""} {set o "exit [lindex $r 0]: [string range [string trim [lindex $r 2]] 0 199]"}
                puts [format "  %-7s %s" $m $o]
            }
            if {[dict get $A keep] ne ""} {
                file mkdir [dict get $A keep]
                writeFile [file join [dict get $A keep] s$seed-$cid.tcl] $text
            }
        }
    }
    set k ""
    foreach issue [lsort [dict keys $knownCount]] {append k ", [dict get $knownCount $issue] of $issue"}
    set th [expr {$THREAD ? ", with thread::send" : ""}]
    set ms {}
    foreach m $modes {lappend ms [lindex $m 0]}
    puts "[llength $seeds] scripts, $total cases$th, modes [join $ms { }], $bad differences$k"
    return [expr {$bad ? 1 : 0}]
}

proc usage {} {
    puts stderr "usage: diff-tclsh.tcl -r RUNNER ?-t TCLSH? ?-n COUNT? ?-s SEED? ?-c CASES? ?-k DIR? ?--tcl 8.6|9.1? ?--aot? ?--only SEED? ?--print? ?--thread auto|on|off?"
    exit 2
}

set A [dict create runner "" tclsh tclsh count 20 seed 1 cases 30 keep "" tcl 8.6 aot 0 only "" print 0 thread auto]
for {set i 0} {$i < [llength $argv]} {incr i} {
    set o [lindex $argv $i]
    switch -- $o {
        --aot {dict set A aot 1}
        --print {dict set A print 1}
        -r - --runner - -t - --tclsh - -n - --count - -s - --seed - -c - --cases - -k - --keep - --tcl - --only - --thread {
            incr i
            if {$i >= [llength $argv]} usage
            set v [lindex $argv $i]
            dict set A [dict get {-r runner --runner runner -t tclsh --tclsh tclsh -n count --count count -s seed --seed seed -c cases --cases cases -k keep --keep keep --tcl tcl --only only --thread thread} $o] $v
        }
        default usage
    }
}
if {[dict get $A runner] eq ""} usage
set work [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] diff-tclsh-[pid]]
file mkdir $work
foreach t {timeout gtimeout} {
    set p [auto_execok $t]
    if {$p ne ""} {set timeoutCmd [list $p 30]; break}
}
set th [dict get $A thread]
if {$th eq "auto"} {
    set THREAD [expr {![catch {exec [dict get $A tclsh] << "puts \[package require Thread\]\n"} r] && [string trim $r] ne ""}]
} else {
    set THREAD [expr {$th eq "on"}]
}
if {[dict get $A only] ne ""} {
    set seeds [list [dict get $A only]]
} else {
    set seeds {}
    for {set i 0} {$i < [dict get $A count]} {incr i} {lappend seeds [expr {[dict get $A seed] + $i}]}
}
if {[dict get $A print]} {
    puts -nonewline [scriptText [genScript [lindex $seeds 0] [dict get $A cases]]]
    file delete -force $work
    exit 0
}
runnerInit
# The scripts of the runs go with their folder, so the gate finds no
# folder left in the temp folder (ztcl#1460).
set rc [catch {compare $seeds} status]
file delete -force $work
if {$rc} {puts stderr $::errorInfo; exit 2}
exit $status
