#!/usr/bin/env python3
# Compares binary data in ztcl with a tclsh on random programs.
#
#   tools/bytes-diff.py -r runner -t tclsh [-b base] [-n count] [-s seed] [-k dir]
#
# Each program makes values with the producers of byte arrays (`binary
# format`, `binary decode`, `encoding convertto`, `read` of a channel in
# binary mode, `string range` of a byte array) and mixes them with
# string commands: `append` of other characters, list and dict commands,
# array keys, `regexp`, `format`, `split`, `string map`, the compares,
# and `binary scan`. Each statement prints its result or its error as
# the hex of its UTF-8 bytes. The runner must have the name `tclsh8.6`
# or `tclsh9.1`, for example a link, so that it acts as a tclsh. The
# output of the two runs must be equal. A difference prints the seed
# and keeps the program in the folder of -k. With -b, a program counts
# only when the runner also differs from the runner `base`, for example a
# build of main: the differences that main has too do not count.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import os
import random
import subprocess
import sys
import tempfile

PRELUDE = r"""
fconfigure stdout -translation lf -encoding utf-8
proc show {tag r} { puts "$tag [binary encode hex [encoding convertto utf-8 $r]]" }
proc run {tag script} {
    if {[catch {uplevel 1 $script} r]} { set r "ERR $r" }
    show $tag $r
}
"""

TEXTS = ["", "abc", "a b c", "{x}", "\\u00e9t\\u00e9", "\\u4e00\\u4e8c", "\\x00\\x01", "\\u00ff\\u0080", "12", "0x10", " 7 ", "\\n", "a\\\\b"]


class Gen:
    def __init__(self, seed, tmp):
        self.r = random.Random(seed)
        self.tmp = tmp
        self.n = 0
        self.out = []

    def var(self):
        return "v%d" % self.r.randrange(6)

    def byte_list(self):
        k = self.r.choice([0, 1, 2, 5, 17, 40, 300])
        pick = self.r.choice(["any", "ascii", "high", "list"])
        bs = []
        for _ in range(k):
            if pick == "ascii":
                bs.append(self.r.randrange(32, 127))
            elif pick == "high":
                bs.append(self.r.randrange(128, 256))
            elif pick == "list":
                bs.append(self.r.choice(b"ab {}\" \\\t\n"))
            else:
                bs.append(self.r.randrange(256))
        return bs

    def text(self):
        return '"%s"' % self.r.choice(TEXTS)

    def producer(self):
        r = self.r
        k = r.randrange(9)
        if k == 0:
            return "[binary format c* {%s}]" % " ".join(str(b) for b in self.byte_list())
        if k == 1:
            return "[binary decode hex %s]" % bytes(self.byte_list()).hex()
        if k == 2:
            import base64
            return "[binary decode base64 %s]" % base64.b64encode(bytes(self.byte_list())).decode()
        if k == 3:
            return "[encoding convertto utf-8 %s]" % self.text()
        if k == 4:
            return "[binary format a*x2A3 %s %s]" % (self.text(), self.text())
        if k == 5:
            data = bytes(self.byte_list())
            self.n += 1
            path = os.path.join(self.tmp, "f%d.bin" % self.n)
            with open(path, "wb") as f:
                f.write(data)
            return "[apply {{p} {set f [open $p rb]; set d [read $f]; close $f; set d}} {%s}]" % path
        if k == 6:
            return "[string range $%s %d %s]" % (self.var(), r.randrange(-1, 20), r.choice(["end", "end-1", "3", "100"]))
        if k == 7:
            return "[string repeat [binary format c %d] %d]" % (r.randrange(256), r.randrange(4))
        return self.text()

    def stmt(self, tag):
        r = self.r
        a, b = self.var(), self.var()
        ops = [
            "set %s %s" % (a, self.producer()),
            "set %s %s" % (a, self.producer()),
            "append %s $%s" % (a, b),
            "append %s %s" % (a, self.text()),
            "string length $%s" % a,
            "string index $%s %s" % (a, r.choice(["0", "1", "end", "end-2", "-1", "50"])),
            "string range $%s %d %s" % (a, r.randrange(-2, 10), r.choice(["end", "2", "end-3", "999"])),
            "string equal $%s $%s" % (a, b),
            "string equal -length %d $%s $%s" % (r.randrange(-1, 6), a, b),
            "string compare $%s $%s" % (a, b),
            "string compare -nocase $%s $%s" % (a, b),
            "expr {$%s eq $%s}" % (a, b),
            "expr {$%s ne $%s}" % (a, b),
            "expr {$%s < $%s}" % (a, b),
            "expr {$%s == $%s}" % (a, b),
            "expr {$%s + 1}" % a,
            "llength $%s" % a,
            "lindex $%s 1" % a,
            "lsort [list $%s $%s abc]" % (a, b),
            "lsearch -exact [list x $%s] $%s" % (a, b),
            "dict set d $%s [string length $%s]; dict get $d $%s" % (a, b, a),
            "set arr($%s) 1; lsort [array names arr]" % a,
            "regexp -inline {[\\x80-\\xff]+} $%s" % a,
            "regexp -all {.} $%s" % a,
            "regsub -all {[a-c]} $%s X" % a,
            "format %%s|%%5s|%%c $%s $%s %d" % (a, b, r.randrange(300)),
            "split $%s {}" % a,
            "split $%s \\x00" % a,
            "string map {a Z \\u00ff Y} $%s" % a,
            "string toupper $%s" % a,
            "string reverse $%s" % a,
            "string first $%s $%s" % (a, b),
            "string last b $%s" % a,
            "string is integer $%s" % a,
            "string trim $%s" % a,
            "string cat $%s $%s" % (a, b),
            "string repeat $%s 2" % a,
            "string replace $%s 1 2 Q" % a,
            "string insert $%s 1 \\u4e00" % a if False else "string tolower $%s" % a,
            "binary scan $%s c* x; set x" % a,
            "binary scan $%s H* x; set x" % a,
            "binary scan $%s a3a* x y; list $x $y" % a,
            "binary encode hex $%s" % a,
            "binary encode base64 $%s" % a,
            "binary encode base64 -maxlen 8 -wrapchar \\u00e9 $%s" % a,
            "binary decode base64 [binary encode base64 $%s]" % a,
            "binary decode hex [binary encode hex $%s]" % a,
            "encoding convertfrom utf-8 $%s" % a,
            "encoding convertto utf-8 $%s" % a,
            "encoding convertfrom iso8859-1 $%s" % a,
            "lappend %s x" % a,
            "concat $%s $%s" % (a, b),
            "join [list $%s $%s] -" % (a, b),
            "string match *a* $%s" % a,
            "switch -- $%s abc {set _ 1} default {set _ 0}" % a,
            "incr %s" % a,
            "scan $%s %%c" % a,
            "string totitle $%s" % a,
        ]
        return "run %s {%s}" % (tag, r.choice(ops))

    def program(self, n):
        lines = [PRELUDE]
        for i in range(6):
            lines.append("set v%d %s" % (i, self.producer()))
        for i in range(n):
            lines.append(self.stmt("s%d" % i))
        lines.append("foreach v {v0 v1 v2 v3 v4 v5} { run $v {set $v} }")
        return "\n".join(lines) + "\n"


def run(cmd, path):
    p = subprocess.run(cmd + [path], capture_output=True, timeout=60)
    return p.returncode, p.stdout, p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-r", required=True, help="the runner, as tclsh8.6 or tclsh9.1")
    ap.add_argument("-t", required=True, help="the reference tclsh")
    ap.add_argument("-n", type=int, default=200)
    ap.add_argument("-s", type=int, default=1)
    ap.add_argument("-k", default=None)
    ap.add_argument("-b", default=None, help="a runner whose differences do not count")
    ap.add_argument("--stmts", type=int, default=40)
    a = ap.parse_args()
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        if a.k:
            os.makedirs(a.k, exist_ok=True)
        for seed in range(a.s, a.s + a.n):
            # The data files of a kept program stay next to it.
            data = os.path.join(a.k, "seed-%d" % seed) if a.k else tmp
            os.makedirs(data, exist_ok=True)
            prog = Gen(seed, data).program(a.stmts)
            path = os.path.join(tmp, "p.tcl")
            with open(path, "w") as f:
                f.write(prog)
            got = run([a.r], path)
            want = run([a.t], path)
            if got[:2] != want[:2] and (not a.b or got[:2] != run([a.b], path)[:2]):
                bad += 1
                print("seed %d differs" % seed)
                if a.k:
                    with open(os.path.join(a.k, "seed-%d.tcl" % seed), "w") as f:
                        f.write(prog)
    print("%d programs, %d differ" % (a.n, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
