#!/usr/bin/env python3
# Runs the scripts in bench/ on ztcl and on one or more reference tclsh.
# The thread scripts are left out: tools/bench-site.py runs them with
# the capabilities that they need.
#
#   python3 -I tools/bench.py [--ztcl PATH] [--tclsh [NAME=]PATH ...] [--runs N]
#
# Each time is the best CPU time (user and system) of N runs of the
# whole process, in milliseconds. Each --tclsh adds a column, such as
# --tclsh 8.6=PATH --tclsh 9.1=PATH. With no NAME, the column has the
# version that the tclsh gives. With no --tclsh, it uses tclsh on the
# PATH. The columns go from the oldest release to the newest.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import glob
import os
import re
import subprocess
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def cpu_ms(cmd):
    p = subprocess.Popen(cmd, stdout=subprocess.DEVNULL)
    _, status, usage = os.wait4(p.pid, 0)
    p.returncode = os.waitstatus_to_exitcode(status)
    if p.returncode != 0:
        sys.exit(f"{cmd} failed with code {p.returncode}")
    return (usage.ru_utime + usage.ru_stime) * 1000


def tclsh_list(words):
    """Gives (label, path) for each --tclsh word NAME=PATH or PATH, the
    oldest release first."""
    out = []
    for w in words:
        name, path = w.split("=", 1) if "=" in w and not os.path.exists(w) else ("", w)
        level = subprocess.run([path], input="puts [info patchlevel]\n",
                               capture_output=True, text=True, check=True).stdout.strip()
        out.append(([int(x) for x in re.findall(r"[0-9]+", level)], "tclsh " + (name or level), path))
    return [(label, path) for _, label, path in sorted(out)]


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--ztcl", default=os.path.join(root, "zig-out", "bin", "ztcl"))
    a.add_argument("--tclsh", action="append", metavar="[NAME=]PATH")
    a.add_argument("--runs", type=int, default=5)
    args = a.parse_args()
    ts = tclsh_list(args.tclsh or ["tclsh"])
    print("| Benchmark | ztcl (ms) | " + " | ".join(f"{label} (ms)" for label, _ in ts) + " |")
    print("|---|---|" + "---|" * len(ts))
    for path in sorted(glob.glob(os.path.join(root, "bench", "*.tcl"))):
        if os.path.basename(path).startswith("thread_"):
            continue
        z = min(cpu_ms([args.ztcl, path]) for _ in range(args.runs))
        t = [min(cpu_ms([tp, path]) for _ in range(args.runs)) for _, tp in ts]
        print(f"| `{os.path.basename(path)}` | {z:.1f} | " + " | ".join(f"{v:.1f}" for v in t) + " |")


main()
