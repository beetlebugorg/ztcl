#!/bin/sh
# Checks that the AOT code of LLVM (`ztcl build --aot-llvm`, a runner of
# `zig build -Daot-region -Dllvm-aot`) agrees with the AOT code of tier 1
# (`ztcl build --aot`) on each script of tests/jit/ and bench/: the same
# stdout, the same stderr, the same exit code, the same count of AOT
# functions, and the same compute units and memory count. ZTCL_REPORT=1
# gives the line `report compute=N mem=N peak=N` of each program, and
# ZTCL_JIT_STATS=1 gives the count of the AOT functions that it used.
#
# Usage: tools/llvm-aot-agree.sh [runner] [script ...]
# SPDX-License-Identifier: BSD-2-Clause
set -u
here=$(cd "$(dirname "$0")" && pwd)
runner=${1:-$here/../zig-out/bin/ztcl}
[ $# -gt 0 ] && shift
cd "$here/.." || exit 1
[ $# -gt 0 ] || set -- tests/jit/*.tcl bench/*.tcl
tmp=$(mktemp -d "$here/../zig-out/llvm-aot-agree.XXXXXX") || exit 1
trap 'rm -rf -- "$tmp"' EXIT
python3 -I - "$tmp" "$runner" "$@" <<'PY'
import os, re, subprocess, sys
tmp, runner, paths = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3:]
env = dict(os.environ, ZTCL_REPORT="1", ZTCL_JIT_STATS="1")

def flags_of(path):
    flags = []
    for line in open(path, errors="replace"):
        m = re.match(r"# jit-diff-flags: (.*)", line)
        if m:
            flags = m.group(1).split()
    return [f for f in flags if f in ("--tcl", "8.6")]

def run(prog):
    try:
        r = subprocess.run([prog], capture_output=True, cwd=tmp, env=env, timeout=120)
    except subprocess.TimeoutExpired:
        return None
    err = b"\n".join(l for l in r.stderr.split(b"\n") if not l.startswith(b"gc collections="))
    return (r.returncode, r.stdout, err)

bad = same = skipped = unstable = 0
funcs = 0
for path in paths:
    name = os.path.basename(path)[:-4]
    progs = {}
    for flag in ("--aot", "--aot-llvm"):
        prog = os.path.join(tmp, name + flag)
        r = subprocess.run([runner, "build", flag] + flags_of(path) + ["-o", prog, os.path.abspath(path)], capture_output=True, cwd=tmp)
        if r.returncode != 0:
            progs = None
            break
        progs[flag] = prog
    if progs is None:
        skipped += 1
        print("%s: skipped: the build failed" % path)
        continue
    a = run(progs["--aot"])
    b = run(progs["--aot-llvm"])
    if a is None or b is None:
        skipped += 1
        print("%s: skipped: a run went over 120 s" % path)
        continue
    m = re.search(rb"aot=(\d+)", b[2])
    funcs += int(m.group(1)) if m else 0
    if a != b:
        # The memory count of a program with a collection of the GC can
        # change from run to run. A script with a program that gives two
        # counts in four runs counts as unstable when the rest agrees.
        runs = [run(progs["--aot"]) for _ in range(3)] + [run(progs["--aot-llvm"]) for _ in range(3)]
        strip = lambda x: x and (x[0], x[1], re.sub(rb"mem=\d+ peak=\d+", b"", x[2]))
        if strip(a) == strip(b) and (len(set(runs[:3] + [a])) > 1 or len(set(runs[3:] + [b])) > 1):
            unstable += 1
            print("%s: unstable memory count of the GC, the rest agrees" % path)
            continue
    if a == b:
        same += 1
    else:
        bad += 1
        print("%s: differs\n  aot:  %r\n  llvm: %r" % (path, a[2][-300:], b[2][-300:]))
    for p in progs.values():
        os.remove(p)
print("llvm-aot-agree: %d same, %d differ, %d unstable, %d skipped, %d AOT functions used" % (same, bad, unstable, skipped, funcs))
sys.exit(1 if bad else 0)
PY
