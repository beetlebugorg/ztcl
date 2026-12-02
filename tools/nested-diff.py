#!/usr/bin/env python3
# Compares ztcl with a tclsh on random programs of compiled commands with
# a nested command in an argument word (ztcl#1230).
#
#   tools/nested-diff.py -r runner -t tclsh [-n count] [-s seed] [-k dir]
#
# The compiler of ztcl gives lassign, foreach, lmap, lindex, and lrange
# a bytecode form, and some forms keep an index into a table of the
# compiled code, such as the table of the names of the variables. A
# nested command in an argument word compiles in the middle of its
# parent and can add to the same tables, so an index that the parent
# takes after the nested compile points to the wrong entry. Each program
# nests these commands in the list words of the others, runs each
# statement in a proc (compiled with local slots) and in a loop at the
# top level, three passes each, and prints the result or the error. The
# runner runs each program twice, with the JIT and with --no-jit. The
# three outputs must be equal. A difference prints the seed and keeps
# the program in the folder of -k.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import os
import random
import subprocess
import sys
import tempfile

NAMES = ["a", "b", "c", "p", "q", "x", "y"]


def gen(r, count):
    def lst():
        return r.choice(["{1 2 3}", "{a b}", "$l", "[list $i x y]", "{{p q} r}"])

    def inner(d):
        k = r.randrange(9) if d < 3 else r.randrange(3)
        v, w = r.choice(NAMES), r.choice(NAMES)
        if k == 0:
            return lst()
        if k == 1:
            return "[list $i]"
        if k == 2:
            return "[string toupper $i]"
        if k == 3:
            return f"[lmap {v} {inner(d + 1)} {{string toupper ${v}}}]"
        if k == 4:
            return f"[lassign {inner(d + 1)} {v}]"
        if k == 5:
            return f"[lindex {inner(d + 1)} {r.choice(['0', '1', 'end'])}]"
        if k == 6:
            return f"[foreach {v} {inner(d + 1)} {{incr cnt}}]"
        if k == 7:
            return f"[lrange {inner(d + 1)} 1 end]"
        return f"[lmap {{{v} {w}}} {inner(d + 1)} {{list ${w} ${v}}}]"

    def stmt():
        k = r.randrange(6)
        v, w = r.choice(NAMES), r.choice(NAMES)
        if k == 0:
            return (f"lassign {inner(0)} {v} {w}; lappend o [info exists {v}] [info exists {w}] "
                    f"[expr {{[info exists {v}] ? ${v} : \"-\"}}]")
        if k == 1:
            return f"set r [lassign {inner(0)} {v}]; lappend o $r ${v}"
        if k == 2:
            return f"foreach {v} {inner(0)} {{ lappend o ${v} }}"
        if k == 3:
            return f"lappend o [lmap {v} {inner(0)} {{ list ${v} }}]"
        if k == 4:
            return f"foreach {v} {inner(0)} {w} {inner(0)} {{ lappend o ${v}/${w} }}"
        return f"lappend o [lindex {inner(0)} 0]"

    out = []
    for t in range(count):
        body = "; ".join(stmt() for _ in range(r.randint(1, 3)))
        loop = f"set o {{}}; set l {{k m n}}; set cnt 0; foreach i {{1 2 3}} {{ {body} }}"
        out.append(f"proc t{t} {{}} {{ {loop}; return $o }}")
        out.append(f'puts "{t}: [catch {{t{t}}} m] $m"')
        out.append(f'set m [catch {{{loop}}} e]; puts "{t}g: $m $o"; unset -nocomplain o a b c p q x y')
    return "\n".join(out) + "\n"


def run(cmd, path):
    p = subprocess.run(cmd + [path], capture_output=True, timeout=60)
    return p.stdout + p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-r", required=True, help="the ztcl runner")
    ap.add_argument("-t", default="tclsh", help="the tclsh")
    ap.add_argument("-n", type=int, default=60, help="the number of programs")
    ap.add_argument("-s", type=int, default=1, help="the first seed")
    ap.add_argument("-k", default="", help="the folder for the programs that differ")
    a = ap.parse_args()
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        for seed in range(a.s, a.s + a.n):
            src = gen(random.Random(seed), 40)
            path = os.path.join(tmp, f"n{seed}.tcl")
            with open(path, "w", encoding="utf-8") as f:
                f.write(src)
            want = run([a.t], path)
            jit = run([a.r], path)
            nojit = run([a.r, "--no-jit"], path)
            if want != jit or want != nojit:
                bad += 1
                print(f"differs: seed {seed} ({'jit' if want != jit else ''}{' no-jit' if want != nojit else ''})")
                if a.k:
                    os.makedirs(a.k, exist_ok=True)
                    with open(os.path.join(a.k, f"n{seed}.tcl"), "w", encoding="utf-8") as f:
                        f.write(src)
    print(f"{a.n - bad} of {a.n} programs equal")
    sys.exit(1 if bad else 0)


main()
