#!/usr/bin/env python3
# Compares the core commands of ztcl with tclsh on generated scripts, for
# wrong results with no error (#1232, the class of #1230).
#
#   tools/diff-tclsh.py -r RUNNER [-t TCLSH] [-n COUNT] [-s SEED] [-c CASES]
#                       [-k DIR] [--tcl 8.6|9.1] [--aot] [--only SEED]
#
# A grammar makes each script from a seed, so a run repeats. A script has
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
# with nested commands in its list word. With a runner that has
# --no-inline (#1249), the plain path of the bytecode is a fourth mode.
#
# When tclsh has the package Thread (--thread auto, the default), the
# script makes a thread ::th, and cases send scripts to it with
# thread::send (sync, -async with vwait, with a variable, an error, a
# return, and to the own thread), or run their whole body in it. The
# runner gets --allow thread,event.
#
# The script runs in tclsh (the reference) and in the runner in three
# modes: --no-jit, --jit-threshold 0, and the default threshold. --aot
# adds a program of `ztcl build --aot` (the runner must be a build of
# `zig build -Daot-region`). The stdout and the exit code of each mode
# must equal those of tclsh, and the compute units and the memory count
# of `--report` must be equal in each mode of the runner (rule 10).
#
# Each case that differs is run alone, and the reducer makes it smaller:
# it tries the top level, foreach, no trace, no share, no catch, fewer
# passes, and the simplest argument of each slot, and keeps each change
# that keeps the difference. The tool prints each smallest case with the
# outputs, keeps it in DIR (-k), and exits with 1 when a case differs.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import os
import random
import re
import subprocess
import sys
import shutil
import tempfile

# The values of the passes: lists, strings, numbers, and dicts, so the
# type of the loop variable changes between passes.
VALUES = ["a b", "c d", "1 2 3", "x", "", "{p q} r", "10", "-3", "k1 v1 k2 v2",
          "a\\ b", "0x10", "3.5", "b a c", "7 7", "{} {}", "abc def ghi", "-1 0 1"]

# The arguments of each kind, from the simplest. $v is the value of the
# pass.
ARGS = {
    "L": ["$v", "[lmap e $v {string map {a z} $e}]", "[lrange $v 0 end]", "[list {*}$v]",
          "[lsort $v]", "[split [join $v ,] ,]", "[lreverse $v]", "[concat $v x]",
          "[lmap e $v {set e}]", "[string trim \" $v \"]",
          "[if {[llength $v] > 1} {lrange $v 1 end} else {list $v}]",
          "[lmap e $v {if {$e eq {a}} continue; set e}]", "[foreach e $v {}]",
          "[lrange [lsort [lrange $v 0 end]] 0 end]", "[dict keys [dict create {*}[lrange [concat $v $v] 0 1]]]",
          "[lreplace [linsert $v 0 [lindex $v end]] end end]", "[lsearch -all -inline [lrange $v 0 end] *]",
          "[split [string trim [join $v { }]] { }]", "[apply {x {lrange $x 0 end}} [lrange $v 0 end]]",
          "[switch -- [llength $v] 1 {list one} default {lrange $v 0 1}]", "[lassign [lrange $v 0 end] x]",
          "[set t [lrange [lsort $v] 0 end]]", "[if {[catch {lindex $v 0}]} {list E} else {lrange $v 0 end}]"],
    "S": ["$v", "[lindex $v 0]", "[string toupper $v]", "[string range $v 0 2]", "[join $v -]",
          "[format %s $v]", "\"<$v>\"", "[string map {a b} $v]", "[set v]",
          "[lindex [lmap e $v {string length $e}] end]",
          "[string range [string toupper [lindex $v 0]] 0 [llength $v]]", "[dict get [dict create k [lindex $v 0]] k]",
          "[string map [list a [lindex $v end]] [join $v]]", "[lindex [lrange [lsort $v] 0 end] end]",
          "[expr {[llength [lrange $v 0 end]] > 1 ? [lindex $v 1] : [string length $v]}]",
          "[set t [string cat [lindex $v 0] [incr ::cnt]]]", "[catch {lindex $v 0}]",
          "[switch -glob -- [lindex $v 0] *a* {string cat A} default {string cat [lindex $v end]}]"],
    "I": ["0", "1", "[llength $v]", "[expr {[llength $v] - 1}]", "[string length $v]",
          "[expr {[llength $v] % 2}]", "[lindex {2 0 1} [llength $v]]",
          "[llength [lrange [lsort $v] 0 end]]", "[string length [lindex [lrange $v 0 end] 0]]",
          "[expr {[llength $v] + [string length [lindex $v 0]]}]", "[dict size [dict create k [llength $v]]]"],
    "X": ["0", "1", "end", "end-1", "[llength $v]", "[expr {[llength $v] - 1}]"],
    "D": ["{k 1 n 2}", "[dict create k [lindex $v 0] n [llength $v]]",
          "[dict create {*}[lrange [concat $v $v] 0 1]]", "[dict merge {k 0} [dict create n $v]]"],
}

# The command of each case: a script that sets r. {K} is an argument of
# kind K.
CMDS = [
    "lassign {L} p q; set r [list $p $q]",
    "set r [lassign {L} p]; lappend r $p",
    "set r [lmap e {L} {string cat $e {S}}]",
    "set r [lmap {a b} {L} {list $b $a}]",
    "set r {}; foreach e {L} {lappend r $e}",
    "set r {}; foreach {a b} {L} {lappend r $b}",
    "set r [lindex {L} {X}]",
    "set r [lindex {L} {I} 0]",
    "set t {L}; lset t {X} {S}; set r $t",
    "set t {L}; lappend t {S} {S}; set r $t",
    "set r [lrange {L} {X} end]",
    "set r [linsert {L} {X} {S}]",
    "set r [lreplace {L} 0 {I} {S}]",
    "set r [lsort -decreasing {L}]",
    "set r [lsort -unique {L}]",
    "set r [lsearch {L} {S}]",
    "set r [lsearch -all -inline {L} *a*]",
    "set r [dict get [dict create {*}{L} k z] k]",
    "set d {D}; dict set d k {S}; set r $d",
    "set r [dict exists {D} k]",
    "set r [list [dict keys {D}] [dict values {D}] [dict size {D}]]",
    "set d {D}; dict lappend d n {S}; set r $d",
    "set d {D}; dict incr d n {I}; set r $d",
    "set d {D}; dict append d k {S}; set r $d",
    "set d {D}; dict unset d k; set r $d",
    "set r [dict replace {D} k {S}]",
    "set r [dict remove {D} n]",
    "set r [dict merge {D} [dict create n {S}]]",
    "set r [dict map {a b} {D} {string cat $b {S}}]",
    "set r [dict filter {D} key k*]",
    "set r {}; dict for {a b} {D} {lappend r $a}",
    "set d {D}; dict with d {set k {S}}; set r $d",
    "set d {D}; dict update d k x {set x {S}}; set r $d",
    "set r [string length {S}]",
    "set r [string index {S} {X}]",
    "set r [string range {S} {I} end]",
    "set r [string map [list a {S}] {S}]",
    "set r [string first a {S}]",
    "set r [string last a {S}]",
    "set r [string repeat {S} 2]",
    "set r [string reverse {S}]",
    "set r [string equal {S} {S}]",
    "set r [string compare {S} {S}]",
    "set r [string match *a* {S}]",
    "set r [string is integer -strict {S}]",
    "set r [string cat {S} {S}]",
    "set r [string replace {S} 0 {I} Z]",
    "set r [string totitle {S}]",
    "set r [string trimleft {S} a]",
    "set r [string tolower [string toupper {S}]]",
    "set r [expr {[string length {S}] * {I}}]",
    "set r [expr {[llength {L}] > 1 ? {S} : {I}}]",
    "set r [expr {{I} + [llength {L}]}]",
    "set t {I}; incr t {I}; set r $t",
    "set t {S}; append t {S} {S}; set r $t",
    "set r [set t {L}]",
    "if {[llength {L}] > 1} {set r A} else {set r B}",
    "set r {}; set i 0; while {$i < [llength {L}]} {lappend r $i; incr i}",
    "set r {}; for {set i 0} {$i < [llength {L}]} {incr i} {lappend r [lindex {L} $i]}",
    "switch -- {S} {a {set r A} {a b} {set r AB} default {set r D}}",
    "switch -glob -- {S} {*a* {set r A} default {set r D}}",
    "set r [list [catch {lindex {L} {X}} m] $m]",
    "try {set r [lindex {L} {X}]} on error m {set r E}",
    "set r [apply {{x} {return [lindex $x 0]}} {L}]",
    "set r [apply {{n} {upvar 1 $n y; return [llength $y]}} v]",
    "set r [apply {{} {uplevel 1 {llength $v}}}]",
    "set r [namespace eval ::dt {set q {S}}]",
    # A link in a namespace wins over the global of the same name, even
    # when its target has no value (oo-20.14): upvar 0, namespace upvar,
    # variable with no value, and the variable of an object.
    "namespace eval ::nl {upvar 0 ::nl::q y}; set ::y G; set r [namespace eval ::nl {set y {S}; list $y [set ::nl::q]}]; lappend r $::y",
    "namespace eval ::nm {}; namespace eval ::nu {namespace upvar ::nm w z}; set ::z G; set r [namespace eval ::nu {set z {S}}]; lappend r $::z [set ::nm::w]",
    "set ::vv G; set r [namespace eval ::nv {variable vv; set vv {S}}]; lappend r $::vv",
    "if {![llength [info commands ::lo]]} {oo::object create ::lo; oo::objdefine ::lo export variable}; namespace eval ::no1 {::lo variable x; set x {S}}; set ::x G; set r [namespace eval ::no2 {::lo variable x; set x}]",
    "set r [apply {{a b} {list $b $a}} {S} {L}]",
    # dict
    "set r [dict get {D}]",
    "set d [dict create]; foreach e {L} {dict incr d $e}; set r $d",
    "set d {D}; dict for {a b} $d {dict set d $a [string cat $b {S}]}; set r $d",
    "set r [dict filter {D} script {a b} {string match *1* $b}]",
    "set r [lsort [dict keys [dict merge {D} {D}]]]",
    "set d {D}; dict set d k n {S}; set r $d",
    "set d {D}; set r [dict exists $d k n]; dict unset d k; lappend r $d",
    "set d {D}; dict update d k x n y {set x [list $y {S}]}; set r $d",
    "set r [dict map {a b} {L} {list $b}]",
    # string
    "set r [string first {S} {S} {I}]",
    "set r [string is list {S}]",
    "set r [string is double -strict {S}]",
    "set r [string trim {S} { -}]",
    "set r [format {%s:%d} {S} {I}]",
    "set r [scan {S} %d]",
    "set r [string wordend {S} {I}]",
    "set r [string range {S} end-{I} end]",
    "set r [string is alpha {S}]",
    "set r [string compare -nocase {S} {S}]",
    "set r [string map -nocase {A x} {S}]",
    "set r [string index {S} end-{I}]",
    # expr
    "set r [expr {{I} / max(1, [llength {L}])}]",
    "set r [expr {{I} ** 2 - {I}}]",
    "set r [expr {{S} eq {S}}]",
    "set r [expr {[lindex {L} 0] in {L}}]",
    "set r [expr {{I} & 3 | ({I} << 2)}]",
    "set r [expr {double({I}) / 4}]",
    "set r [expr {{S} < {S}}]",
    "set r [expr {int({I} * 1.5) % 3}]",
    "set r [expr {!{I} || [string length {S}]}]",
    "set r [expr {[llength {L}] ? [lindex {L} end] : {S}}]",
    "set t {I}; set r [expr {$t + $t}]; incr t; lappend r $t",
    "set r [expr {abs({I} - 5) + min({I}, 2)}]",
    # upvar and uplevel
    "set r [apply {{n s} {upvar 1 $n y; lappend y $s; llength $y}} v {S}]",
    "set w {L}; set r [apply {{} {upvar 1 w y; set y [lreverse $y]; return}}]; lappend r $w",
    "set r [apply {{} {uplevel 1 {set u {S}}; uplevel 1 {string length $u}}}]",
    "set r [apply {{s} {upvar #0 ::g y; set y $s}} {S}]; lappend r $::g",
    "set r [apply {{} {apply {{} {uplevel 2 {llength $v}}}}}]",
    "set w {D}; set r [apply {{s} {upvar 1 w y; dict set y k $s; dict get $y k}} {S}]",
    # a coroutine in the case
    "set r [coroutine cc[incr ::cn] apply {{x} {yield [llength $x]; lindex $x 0}} {L}]; lappend r [cc$::cn]",
    "set r [list [coroutine cc[incr ::cn] apply {{x} {foreach e $x {yield $e}; return E}} {L}]]; while {[info commands cc$::cn] ne {}} {lappend r [cc$::cn]}",
    "set r [coroutine cc[incr ::cn] apply {{s} {set a [yield 1]; string cat $a $s}} {S}]; lappend r [cc$::cn {S}]",
    # traces
    "set t {L}; trace add variable t write {apply {{a b c} {upvar 1 $a x; set x [string cat $x]}}}; lappend t {S}; set r $t",
    "set t {S}; trace add variable t read {apply {{a b c} {upvar 1 $a x; append x !}}}; set r [string length $t]",
    "set t {I}; trace add variable t write {apply {{a b c} {upvar 1 $a x; set x [expr {$x * 2}]}}}; incr t; set r $t",
    "array set ar {}; set ::tw {}; trace add variable ar write {apply {{a b c} {lappend ::tw $b}}}; set ar(x) {S}; set ar(y) 1; set r [list $::tw [lsort [array names ar]]]; unset ar",
    "set t {L}; set ::tu {}; trace add variable t unset {apply {{a b c} {set ::tu U}}}; unset t; set r $::tu",
]

# The laws of the manual pages (method 5 of
# docs/dev/fast-path-proofs.md). Each case sets r to 1 when the law
# holds. The list words take the arguments of the kind L, so the shapes
# of #1230 (lmap, foreach, and lassign nested in the list word) come
# into each law. A law that gives 0 in tclsh is a fault of the law, and
# the tool reports it.
LAWS = [
    # lassign sets each name to the item of its place, and gives the rest.
    "set l {L}; set rest [lassign $l a b]; set r [expr {$a eq [lindex $l 0] && $b eq [lindex $l 1] && $rest eq [lrange $l 2 end]}]",
    "set l {L}; lassign $l a; set r [expr {$a eq [lindex $l 0]}]",
    # lmap with a body of set gives the list back.
    "set l {L}; set r [expr {[lmap e $l {set e}] eq [lrange $l 0 end]}]",
    # foreach and lmap with the same body visit the same items.
    "set l {L}; set f {}; foreach e $l {lappend f [string length $e]}; set r [expr {$f eq [lmap e $l {string length $e}]}]",
    "set l {L}; set f {}; foreach {a b} $l {lappend f $b $a}; set r [expr {$f eq [concat {*}[lmap {a b} $l {list $b $a}]]}]",
    # lreverse twice, and lsort of a sorted list, give the same list.
    "set l {L}; set r [expr {[lreverse [lreverse $l]] eq [lrange $l 0 end]}]",
    "set l {L}; set r [expr {[lsort [lsort $l]] eq [lsort $l]}]",
    # An item that lset, linsert, or lappend puts in a list is there after.
    "set l {L}; set s {S}; if {[llength $l]} {lset l 0 $s; set r [expr {[lindex $l 0] eq $s}]} else {set r E}",
    "set l {L}; set s {S}; set r [expr {[lindex [linsert $l 0 $s] 0] eq $s}]",
    "set l {L}; set n [llength $l]; lappend l {S}; set r [expr {[llength $l] == $n + 1}]",
    # llength of a concat is the sum, and lrange 0 end keeps the length.
    "set l {L}; set r [expr {[llength [concat $l $l]] == 2 * [llength $l]}]",
    "set l {L}; set r [expr {[llength [lrange $l 0 end]] == [llength $l]}]",
    # dict set, then dict get, gives the value; dict unset removes the key.
    "set s {S}; set d {D}; dict set d q $s; set r [expr {[dict get $d q] eq $s}]",
    "set d {D}; dict unset d k; set r [expr {![dict exists $d k]}]",
    # A string is its two parts, and string reverse twice gives it back.
    "set s {S}; set r [expr {[string range $s 0 1][string range $s 2 end] eq $s && [string reverse [string reverse $s]] eq $s}]",
]
LAW_SET = set(LAWS)

# The cases of thread::send, with --thread: ::th is a thread of the
# script.
THREAD_CMDS = [
    "set r [thread::send $::th [list lrange {L} 0 end]]",
    "set r [thread::send $::th [list llength {L}]]",
    "thread::send $::th [list set x {S}]; set r [thread::send $::th {set x}]",
    "set r [list [catch {thread::send $::th [list lindex {L} {X}]} m] $m]",
    "set r [list [catch {thread::send $::th {return z}} m] $m]",
    "set r [list [catch {thread::send $::th {error boom}} m] $m]",
    "set r [list [thread::send $::th [list string toupper {S}] sv] $sv]",
    "thread::send -async $::th [list string toupper {S}] ::ar1; vwait ::ar1; set r $::ar1",
    "set r [thread::send $::th [list dict get [dict create k {S}] k]]",
    "set r [thread::send [thread::id] [list lsort {L}]]",
]

# The faults that have an issue: a case whose text matches is counted
# under its issue and not reduced.
KNOWN = [
    ("#1236", re.compile(r"\bstring replace\b")),
    # With --tcl 8.6, set in namespace eval writes a global that was
    # unset: a case of the namespace context or with namespace eval.
    ("#1237", re.compile(r"\bnamespace eval\b")),
]

CONTEXTS = ["top", "proc", "lambda", "coroutine", "namespace", "upvar", "uplevel"]
# --thread adds the thread cases and the context of a body that runs in
# the thread ::th.
THREAD = False
# The traces on the loop variable: none, an empty write trace, a
# write trace that sets the value again as a string, and a
# read trace.
TRACES = [
    "",
    "trace add variable v write {apply {{a b c} {}}}; ",
    "trace add variable v write {apply {{a b c} {upvar 1 $a x; set x [string cat $x]}}}; ",
    "trace add variable v read {apply {{a b c} {}}}; ",
]
LOOPS = ["foreach", "for", "while"]


class Case:
    def __init__(self, cmd, slots, context, loop, trace, share, guard, vals):
        self.cmd, self.slots, self.context, self.loop = cmd, slots, context, loop
        self.trace, self.share, self.guard, self.vals = trace, share, guard, vals

    def copy(self, **kw):
        c = Case(self.cmd, list(self.slots), self.context, self.loop, self.trace, self.share, self.guard, list(self.vals))
        for k, x in kw.items():
            setattr(c, k, x)
        return c


def kinds(cmd):
    return re.findall(r"\{([LSIXD])\}", cmd)


def gen_case(r):
    cmd = r.choice(CMDS + LAWS + (THREAD_CMDS if THREAD else []))
    slots = [r.randrange(len(ARGS[k])) for k in kinds(cmd)]
    vals = [r.choice(VALUES) for _ in range(r.randint(2, 4))]
    contexts = CONTEXTS + ["thread"] if THREAD else CONTEXTS
    context = r.choice(contexts)
    # A body in the thread has no ::th of its own.
    if context == "thread" and "::th" in cmd:
        context = "top"
    trace = r.randrange(1, len(TRACES)) if r.random() < 0.3 else 0
    return Case(cmd, slots, context, r.choice(LOOPS), trace, r.random() < 0.3, r.random() < 0.6, vals)


def tcl_list(items):
    return " ".join("{" + x + "}" for x in items)


def render(c, cid):
    it = iter(c.slots)
    cmd = re.sub(r"\{([LSIXD])\}", lambda m: ARGS[m.group(1)][next(it)], c.cmd)
    body = cmd
    if c.share:
        body = "set keep $v; " + body
    if c.guard:
        body = "if {[catch {" + body + "}]} {set r E}"
    body += "; lappend out [list $r]"
    if c.loop == "foreach":
        loop = "foreach v $vals {" + body + "}"
    elif c.loop == "for":
        loop = "for {set j 0} {$j < [llength $vals]} {incr j} {set v [lindex $vals $j]; " + body + "}"
    else:
        loop = "set j 0; while {$j < [llength $vals]} {set v [lindex $vals $j]; incr j; " + body + "}"
    pre = "set out {}; "
    if c.trace:
        pre += "set v {}; " + TRACES[c.trace]
    code = pre + loop
    vals = "{" + tcl_list(c.vals) + "}"
    if c.context == "top":
        return "set vals %s; %s; puts \"%s $out\"; unset -nocomplain v out r vals\n" % (vals, code, cid)
    if c.context == "proc":
        return ("proc p%s {vals} {%s; return $out}\n" % (cid, code)
                + "puts \"%s [p%s %s] [p%s %s] [p%s %s]\"\n" % (cid, cid, vals, cid, vals, cid, vals))
    if c.context == "lambda":
        return "puts \"%s [apply {{vals} {%s; return $out}} %s]\"\n" % (cid, code, vals)
    if c.context == "coroutine":
        return ("proc q%s {vals} {yield; %s; return $out}\n" % (cid, code)
                + "coroutine co%s q%s %s\nputs \"%s [co%s]\"\n" % (cid, cid, vals, cid, cid))
    if c.context == "upvar":
        return ("proc p%s {name} {upvar 1 $name vals; %s; return $out}\n" % (cid, code)
                + "set vals%s %s; puts \"%s [p%s vals%s]\"\n" % (cid, vals, cid, cid, cid))
    if c.context == "uplevel":
        return ("proc u%s {} {uplevel 1 {%s}}\n" % (cid, code)
                + "proc p%s {vals} {u%s; return $out}\n" % (cid, cid)
                + "puts \"%s [p%s %s] [p%s %s]\"\n" % (cid, cid, vals, cid, vals))
    if c.context == "thread":
        return ("puts \"%s [thread::send $::th {set ::cn 0; set vals %s; %s; set out}]\"\n" % (cid, vals, code))
    return ("namespace eval ::n%s {variable vals %s; %s; puts \"%s $out\"}\n" % (cid, vals, code, cid))


def gen_script(seed, count):
    r = random.Random(seed)
    cases = [gen_case(r) for _ in range(count)]
    # A case with no catch can end the script, so those cases come last.
    cases.sort(key=lambda c: not c.guard)
    return cases


def script_text(cases, ids=None):
    ids = ids or ["c%d" % i for i in range(len(cases))]
    pre = "set ::cn 0\n"
    if THREAD:
        pre += "package require Thread\nset ::th [thread::create]\n"
    return pre + "".join(render(c, i) for c, i in zip(cases, ids))


class Runner:
    def __init__(self, args, work):
        self.a, self.work = args, work
        self.modes = [("no-jit", ["--no-jit"]), ("jit0", ["--jit-threshold", "0"]), ("jit", [])]
        # The plain path of method 1 (#1249), when the runner has it.
        probe_path = os.path.join(work, "probe.tcl")
        with open(probe_path, "w", encoding="utf-8", newline="\n") as f:
            f.write("puts ok\n")
        try:
            probe = subprocess.run([args.runner, "--no-inline", probe_path], capture_output=True, timeout=30)
            if probe.returncode == 0 and probe.stdout.strip() == b"ok":
                self.modes.append(("no-inline", ["--no-inline"]))
        except (OSError, subprocess.TimeoutExpired):
            pass

    def run(self, cmd):
        try:
            p = subprocess.run(cmd, capture_output=True, timeout=30)
        except subprocess.TimeoutExpired:
            return ("timeout", "", "")
        return (p.returncode, p.stdout.decode("utf-8", "replace").replace("\r\n", "\n"),
                p.stderr.decode("utf-8", "replace").replace("\r\n", "\n"))

    def all(self, text):
        path = os.path.join(self.work, "t.tcl")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        out = {"tclsh": self.run([self.a.tclsh, path])}
        base = [self.a.runner, "--tcl", self.a.tcl, "--report", "--gc", "off"]
        if THREAD:
            base += ["--allow", "thread,event"]
        for name, flags in self.modes:
            out[name] = self.run(base + flags + [path])
        if self.a.aot:
            exe = os.path.join(self.work, "t-aot" + (".exe" if os.name == "nt" else ""))
            b = self.run([self.a.runner, "build", "--aot", "--tcl", self.a.tcl, "-o", exe, path])
            out["aot"] = self.run([exe]) if b[0] == 0 else ("build failed", b[1], b[2])
        return out


def report(err):
    m = re.search(r"report compute=(\d+) mem=(\d+)", err)
    return m.groups() if m else None


def lines(out):
    d = {}
    for ln in out.splitlines():
        cid, _, rest = ln.partition(" ")
        d[cid] = rest
    return d


def differences(out, ids):
    """The ids of the cases that differ, with the modes and the kind."""
    ref = out["tclsh"]
    refl = lines(ref[1])
    found = {}
    for mode, res in out.items():
        if mode == "tclsh":
            continue
        got = lines(res[1])
        for cid in ids:
            if got.get(cid) != refl.get(cid):
                found.setdefault(cid, set()).add(mode)
                # A case with no line ended the script in one of the two
                # runs: the cases after it have no line there either.
                if got.get(cid) is None or refl.get(cid) is None:
                    break
        if res[0] != ref[0] and not found:
            found.setdefault("exit", set()).add(mode)
    reps = {m: report(out[m][2]) for m in out if m not in ("tclsh", "aot", "no-inline")}
    if len({r for r in reps.values()}) > 1:
        found.setdefault("report", set()).update(reps)
    return found


def still(runner, case, modes):
    """True when the case alone still differs in one of the modes."""
    out = runner.all(script_text([case], ["c0"]))
    d = differences(out, ["c0"])
    return bool(set().union(*d.values()) & modes) if d else False


def reduce(runner, case, modes):
    tries = 0
    changed = True
    while changed and tries < 200:
        changed = False
        steps = []
        if case.context != "top":
            steps.append(case.copy(context="top"))
        if case.loop != "foreach":
            steps.append(case.copy(loop="foreach"))
        for f in ("trace", "share", "guard"):
            if getattr(case, f):
                steps.append(case.copy(**{f: False}))
        for i in range(len(case.vals)):
            if len(case.vals) > 1:
                steps.append(case.copy(vals=case.vals[:i] + case.vals[i + 1:]))
        for i, s in enumerate(case.slots):
            for simpler in range(s):
                sl = list(case.slots)
                sl[i] = simpler
                steps.append(case.copy(slots=sl))
        for c in steps:
            tries += 1
            if still(runner, c, modes):
                case, changed = c, True
                break
    return case


def known(text):
    for issue, rx in KNOWN:
        if rx.search(text):
            return issue
    return None


def reduce_context(runner, cases, target, modes):
    """The fewest other cases of the script with which the target case
    still differs: a case that changes a state that the target reads."""
    keep = [i for i in range(len(cases)) if i != target]
    changed = True
    while changed:
        changed = False
        for i in list(keep):
            trial = [j for j in keep if j != i]
            sub = [cases[j] for j in sorted(trial + [target])]
            ids = ["c%d" % j for j in sorted(trial + [target])]
            out = runner.all(script_text(sub, ids))
            d = differences(out, ["c%d" % target])
            if d and set().union(*d.values()) & modes:
                keep, changed = trial, True
    order = sorted(keep + [target])
    return script_text([cases[j] for j in order], ["c%d" % j for j in order])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-r", "--runner", required=True)
    ap.add_argument("-t", "--tclsh", default="tclsh")
    ap.add_argument("-n", "--count", type=int, default=20)
    ap.add_argument("-s", "--seed", type=int, default=1)
    ap.add_argument("-c", "--cases", type=int, default=30)
    ap.add_argument("-k", "--keep")
    ap.add_argument("--tcl", default="8.6")
    ap.add_argument("--aot", action="store_true")
    ap.add_argument("--only", type=int, help="run only the script of this seed")
    ap.add_argument("--print", action="store_true", help="print the script of --only and stop")
    ap.add_argument("--thread", choices=["auto", "on", "off"], default="auto",
                    help="the cases of thread::send: auto when tclsh has the package Thread")
    a = ap.parse_args()
    global THREAD
    if a.thread == "auto":
        try:
            p = subprocess.run([a.tclsh], input=b"puts [package require Thread]\n", capture_output=True, timeout=30)
            THREAD = p.returncode == 0 and bool(p.stdout.strip())
        except (OSError, subprocess.TimeoutExpired):
            THREAD = False
    else:
        THREAD = a.thread == "on"
    seeds = [a.only] if a.only is not None else range(a.seed, a.seed + a.count)
    if a.print:
        sys.stdout.write(script_text(gen_script(seeds[0], a.cases)))
        return 0
    work = tempfile.mkdtemp(prefix="diff-tclsh-")
    try:
        return compare(a, seeds, work)
    finally:
        # The scripts of the runs go with their folder, so the gate finds
        # no folder left in the temp folder (ztcl#1460).
        shutil.rmtree(work, ignore_errors=True)


def compare(a, seeds, work):
    """Runs the scripts of each seed in each mode in the folder `work`,
    prints each difference, and gives the exit status."""
    runner = Runner(a, work)
    total = bad = 0
    seen = set()
    known_count = {}
    for seed in seeds:
        cases = gen_script(seed, a.cases)
        ids = ["c%d" % i for i in range(len(cases))]
        total += len(cases)
        out = runner.all(script_text(cases, ids))
        found = differences(out, ids)
        refl = lines(out["tclsh"][1])
        for i, c in enumerate(cases):
            if c.cmd in LAW_SET and "0" in (refl.get(ids[i]) or "").split():
                bad += 1
                print("seed %d: the law of %s gives 0 in tclsh: %s" % (seed, ids[i], c.cmd))
        for cid, modes in sorted(found.items()):
            if cid in ("exit", "report"):
                bad += 1
                print("seed %d: %s differs in %s" % (seed, cid, " ".join(sorted(modes))))
                continue
            case = cases[int(cid[1:])]
            issue = known(render(case, "c0"))
            if issue:
                known_count[issue] = known_count.get(issue, 0) + 1
                continue
            if not still(runner, case, modes):
                text = reduce_context(runner, cases, int(cid[1:]), modes)
                # A known fault can come from one of the other cases.
                issue = known(text)
                if issue:
                    known_count[issue] = known_count.get(issue, 0) + 1
                    continue
                bad += 1
                print("== seed %d %s (%s), with other cases" % (seed, cid, " ".join(sorted(modes))))
                print(text.rstrip())
                res = runner.all(text)
                for m, r in res.items():
                    print("  %-7s %s" % (m, r[1].strip()[:300]))
                continue
            small = reduce(runner, case, modes)
            text = script_text([small], ["c0"])
            issue = known(text)
            if issue:
                known_count[issue] = known_count.get(issue, 0) + 1
                continue
            if text in seen:
                continue
            seen.add(text)
            bad += 1
            res = runner.all(text)
            print("== seed %d %s (%s)" % (seed, cid, " ".join(sorted(modes))))
            print(text.rstrip())
            for m, r in res.items():
                print("  %-7s %s" % (m, (r[1].strip() or "exit %s: %s" % (r[0], r[2].strip()[:200]))))
            if a.keep:
                os.makedirs(a.keep, exist_ok=True)
                with open(os.path.join(a.keep, "s%d-%s.tcl" % (seed, cid)), "w", encoding="utf-8", newline="\n") as f:
                    f.write(text)
    k = "".join(", %d of %s" % (n, i) for i, n in sorted(known_count.items()))
    th = ", with thread::send" if THREAD else ""
    modes = " ".join(m for m, _ in runner.modes)
    print("%d scripts, %d cases%s, modes %s, %d differences%s" % (len(seeds), total, th, modes, bad, k))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
