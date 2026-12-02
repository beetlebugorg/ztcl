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
# of its passes.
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
    "set r [apply {{a b} {list $b $a}} {S} {L}]",
]

# The faults that have an issue: a case whose text matches is counted
# under its issue and not reduced.
KNOWN = [
    # A compiled lassign, foreach, or lmap with another of them at any
    # depth of its list word.
    ("#1230", re.compile(r"\b(lassign|foreach|lmap) (\{[^{}]*\} |[a-z]+ )?\[[^\n]*?\b(lmap|foreach|lassign)\b")),
    ("#1236", re.compile(r"\bstring replace\b")),
    # With --tcl 8.6, set in namespace eval writes a global that was
    # unset: a case of the namespace context or with namespace eval.
    ("#1237", re.compile(r"\bnamespace eval\b")),
]

CONTEXTS = ["top", "proc", "lambda", "coroutine", "namespace"]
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
    cmd = r.choice(CMDS)
    slots = [r.randrange(len(ARGS[k])) for k in kinds(cmd)]
    vals = [r.choice(VALUES) for _ in range(r.randint(2, 4))]
    return Case(cmd, slots, r.choice(CONTEXTS), r.choice(LOOPS), r.random() < 0.2, r.random() < 0.3, r.random() < 0.6, vals)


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
        pre += "set v {}; trace add variable v write {apply {{a b c} {}}}; "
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
    return ("namespace eval ::n%s {variable vals %s; %s; puts \"%s $out\"}\n" % (cid, vals, code, cid))


def gen_script(seed, count):
    r = random.Random(seed)
    cases = [gen_case(r) for _ in range(count)]
    # A case with no catch can end the script, so those cases come last.
    cases.sort(key=lambda c: not c.guard)
    return cases


def script_text(cases, ids=None):
    ids = ids or ["c%d" % i for i in range(len(cases))]
    return "".join(render(c, i) for c, i in zip(cases, ids))


class Runner:
    def __init__(self, args, work):
        self.a, self.work = args, work
        self.modes = [("no-jit", ["--no-jit"]), ("jit0", ["--jit-threshold", "0"]), ("jit", [])]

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
    reps = {m: report(out[m][2]) for m in out if m not in ("tclsh", "aot")}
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
    a = ap.parse_args()
    seeds = [a.only] if a.only is not None else range(a.seed, a.seed + a.count)
    if a.print:
        sys.stdout.write(script_text(gen_script(seeds[0], a.cases)))
        return 0
    work = tempfile.mkdtemp(prefix="diff-tclsh-")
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
    print("%d scripts, %d cases, %d differences%s" % (len(seeds), total, bad, k))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
