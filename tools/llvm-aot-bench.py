#!/usr/bin/env python3
# Compares the interpreter, the JIT, the AOT code of tier 1, and the AOT
# code of the LLVM spike (-Dllvm-aot), with and without TBAA, on the
# scripts of bench/. Times are in milliseconds. "prog interp" is a
# program of `ztcl build --no-jit`: the start of a program with no AOT code. It gives
# the median wall time of N runs of each form, the time of each
# `ztcl build --aot`, and the bytes of AOT code. Each form must give the
# output of the interpreter.
#
# Usage: python3 -I tools/llvm-aot-bench.py RUNNER [--runs N] [script ...]
#   RUNNER: a runner of
#   `zig build -Doptimize=ReleaseFast -Daot-region -Dllvm-aot`. Each AOT
#   program has this runner as its runtime: `--aot` gives the code of
#   tier 1, and `--aot-llvm` gives the code of LLVM.
# --repeat N runs the last `puts` line of each script N times, so the
# time of the procs is large next to the start of the process. The
# programs and the scripts of --repeat go in zig-out/llvm-aot-bench/.
# SPDX-License-Identifier: BSD-2-Clause
import argparse, os, re, statistics, subprocess, sys, time

p = argparse.ArgumentParser()
p.add_argument("runner")
p.add_argument("--runs", type=int, default=5)
p.add_argument("--repeat", type=int, default=1, help="run the last puts line of each script N times")
p.add_argument("scripts", nargs="*")
args = p.parse_args()
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(here)
out = os.path.join(root, "zig-out", "llvm-aot-bench")
os.makedirs(out, exist_ok=True)
scripts = args.scripts or ["sum", "fib", "nested", "dsum", "foreach", "dict", "dictgrow", "strbuild", "readloop"]
base = os.path.abspath(args.runner)


def build(flag, script, prog):
    """The time of the build, the AOT functions, the procs, and the bytes of AOT code."""
    t0 = time.perf_counter()
    r = subprocess.run([base, "build", flag, "-o", prog, script], capture_output=True, text=True, cwd=out)
    dt = time.perf_counter() - t0
    m = re.search(r"aot: (\d+) of (\d+) procs, (\d+) of", r.stdout + r.stderr)
    if flag == "--no-jit" and r.returncode == 0:
        return dt, 0, 0, 0
    if r.returncode != 0 or not m:
        sys.exit(f"build failed: {flag} {script}: {r.stdout}{r.stderr}")
    return dt, int(m.group(1)), int(m.group(2)), int(m.group(3))


def timed(argv):
    times = []
    text = None
    for _ in range(args.runs):
        t0 = time.perf_counter()
        r = subprocess.run(argv, capture_output=True, text=True, cwd=out)
        times.append(time.perf_counter() - t0)
        text = (r.returncode, r.stdout, r.stderr)
    return statistics.median(times) * 1000, text


forms = [("prog", "--no-jit"), ("AOT", "--aot"), ("LLVM", "--aot-llvm"), ("LLVM+TBAA", "--aot-llvm-tbaa")]
print("| script | interp | JIT | prog interp | AOT | LLVM | LLVM+TBAA | AOT/LLVM | AOT build s | LLVM build s | AOT bytes | LLVM bytes | procs |")
print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
bad = 0
for name in scripts:
    script = os.path.join(root, "bench", name + ".tcl")
    if args.repeat > 1:
        lines = open(script).read().rstrip("\n").split("\n")
        k = max(i for i, l in enumerate(lines) if l.startswith("puts ["))
        lines[k] = "for {set rep 0} {$rep < %d} {incr rep} { %s }" % (args.repeat, lines[k])
        script = os.path.join(out, name + ".tcl")
        open(script, "w").write("\n".join(lines) + "\n")
    built = {}
    for label, flag in forms:
        prog = os.path.join(out, name + flag)
        built[label] = (prog,) + build(flag, script, prog)
    ti, oi = timed([base, "--no-jit", script])
    tj, oj = timed([base, script])
    t = {"interp": ti, "JIT": tj}
    outs = {"JIT": oj}
    for label, _ in forms:
        t[label], outs[label] = timed([built[label][0]])
    for label, o in outs.items():
        if o != oi:
            bad += 1
            print(f"MISMATCH {name} {label}: {o!r} != {oi!r}", file=sys.stderr)
    ba, bl = built["AOT"], built["LLVM"]
    print(f"| {name} | {t['interp']:.0f} | {t['JIT']:.0f} | {t['prog']:.0f} | {t['AOT']:.0f} | {t['LLVM']:.0f} | {t['LLVM+TBAA']:.0f} | {t['AOT'] / t['LLVM']:.2f} | {ba[1]:.2f} | {bl[1]:.2f} | {ba[4]} | {bl[4]} | {bl[2]}/{bl[3]} |")
sys.exit(1 if bad else 0)
