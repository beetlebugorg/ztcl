// Scripts that call themselves with no end, for wasm-recursion.mjs and
// wasm-recursion-browser.mjs.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
export const kinds = {
  proc: "proc r {} {r}; r",
  words: "proc r {a b c d} {r $a $b $c $d}; r 1 2 3 4",
  uplevel: "proc r {} {uplevel 1 r}; r",
  expr: "proc r {} {expr {[r] + 1}}; r",
  subst: "proc r {} {subst {[r]}}; r",
  loops: "proc r {} {foreach x 1 {if 1 {while 1 {r}}}}; r",
  catch: "proc r {} {catch {r} m; error $m}; r",
  trace: "set n 0; proc t {args} {incr ::n; set ::w$::n 1; trace add variable ::w$::n write t; set ::w$::n 2}; t",
  dict: "proc r {} {dict for {k v} {a 1} {r}}; r",
  lmap: "proc r {} {lmap x {1 2} {r}}; r",
  apply: "set f {f {apply $f $f}}; apply $f $f",
  method: "catch {oo::class create C {method m {} {my m}}}; [C new] m",
  unknown: "proc unknown args {nosuch$args}; zz",
  ensemble: "namespace eval n {namespace export r; proc r {} {n r}; namespace ensemble create}; n r",
  lsort: "proc c {a b} {lsort -command c {1 2}; return 0}; c 1 2",
  regsub: "proc r {m} {regsub -all -command . ab r}; r x",
  try: "proc r {} {try {r} finally {set x 1}}; r",
  eval: "proc r {} {eval {r}}; r",
  nseval: "proc r {} {namespace eval n2 {r}}; r",
  readtrace: "set ::i 0; proc t {n args} {set v ::v[incr ::i]; set $v 1; trace add variable $v read t; set $v}; set ::v0 1; trace add variable ::v0 read t; set ::v0",
  uplevelsort: "proc c {a b} {uplevel 1 {lsort -command c {3 1 2}}; return 0}; c 1 2",
  dictwith: "proc r {} {set q {a 1}; dict with q {r}}; r",
};
