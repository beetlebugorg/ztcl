#!/usr/bin/env python3
# The nightly benchmarks of .github/workflows/bench-nightly.yml.
#
#   python3 -I tools/bench-nightly.py run --ztcl PATH [--tclsh PATH] --out FILE
#   python3 -I tools/bench-nightly.py compare --dir DIR [--repo OWNER/NAME] --out FILE
#
# `run` measures each task and writes one TSV file for the night: lines
# of `# key value` (the commit, the date, the host), then one line
# `task<TAB>unit<TAB>value` for each task. The tasks:
#   - each script of bench/ that is no thread script: CPU ms of the
#     whole process, best of 5, with the default flags and `--no-jit`,
#     and the user instructions in millions when perf can count;
#   - each thread script: the ms of each line that it prints, best of 3;
#   - each script of bench/size/: wall ms, best of 3;
#   - the start: wall ms of `puts hi`, median of 21;
#   - the size of the runner in bytes.
# With --tclsh, each script of bench/ also has a row for that tclsh: a
# reference for the reader, outside the rule below.
#
# `compare` reads the files of DIR, one for each night, in the order of
# their names, and writes the body of the issue of a regression to FILE:
# a task whose value is more than 15 % above the median of the 7 nights
# before the last two, on both of the last two nights. One slow night is
# noise and starts nothing. It prints the count of such tasks, and FILE
# is empty when the count is 0. It needs at least 9 nights.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import datetime
import glob
import os
import platform
import re
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The rule of `compare`.
limit = 1.15
base_nights = 7


def cpu_ms(cmd):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return 1000 * ((after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime))


def wall_ms(cmd):
    t = time.perf_counter()
    subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    return 1000 * (time.perf_counter() - t)


def instructions(cmd):
    if shutil.which("perf") is None:
        return None
    with tempfile.NamedTemporaryFile("r", suffix=".perf") as f:
        subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u", "-o", f.name, "--"] + cmd,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        for line in f.read().splitlines():
            parts = line.split(",")
            if len(parts) > 2 and "instructions" in parts[2] and parts[0].strip().isdigit():
                return int(parts[0]) / 1e6
    return None


def git(*words):
    return subprocess.run(["git", *words], cwd=root, capture_output=True, text=True, check=False).stdout.strip()


def run(args):
    z = os.path.abspath(args.ztcl)
    rows = []
    scripts = sorted(p for p in glob.glob(os.path.join(root, "bench", "*.tcl"))
                     if not os.path.basename(p).startswith("thread_"))
    for p in scripts:
        name = "bench/" + os.path.basename(p)
        for mode, flags in (("default", []), ("no-jit", ["--no-jit"])):
            rows.append((f"{name} {mode}", "cpu_ms", min(cpu_ms([z, *flags, p]) for _ in range(5))))
            n = instructions([z, *flags, p])
            if n is not None:
                rows.append((f"{name} {mode}", "minstr", n))
        if args.tclsh:
            rows.append((f"tclsh {name}", "cpu_ms", min(cpu_ms([args.tclsh, p]) for _ in range(5))))
    for p in sorted(glob.glob(os.path.join(root, "bench", "thread_*.tcl"))):
        best = {}
        for _ in range(3):
            text = subprocess.run([z, "--allow", "thread,event,package,clock", p],
                                  capture_output=True, text=True, check=False).stdout
            for m in re.finditer(r"^(\S+) ([0-9]+)", text, re.M):
                v = int(m.group(2))
                best[m.group(1)] = min(v, best.get(m.group(1), v))
        for line, v in best.items():
            rows.append((f"bench/{os.path.basename(p)} {line}", "ms", v))
    for p in sorted(glob.glob(os.path.join(root, "bench", "size", "*.tcl"))):
        rows.append((f"bench/size/{os.path.basename(p)}", "wall_ms", min(wall_ms([z, p]) for _ in range(3))))
    with tempfile.TemporaryDirectory() as work:
        hi = os.path.join(work, "hi.tcl")
        with open(hi, "w") as f:
            f.write("puts hi\n")
        rows.append(("start", "wall_ms", statistics.median(wall_ms([z, hi]) for _ in range(21))))
    rows.append(("size", "bytes", os.path.getsize(z)))
    head = {
        "commit": git("rev-parse", "HEAD"),
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": f"{platform.machine()} {os.cpu_count()} CPUs",
        "version": subprocess.run([z, "version"], capture_output=True, text=True, check=False).stdout.strip(),
    }
    with open(args.out, "w") as f:
        for k, v in head.items():
            f.write(f"# {k} {v}\n")
        for task, unit, v in rows:
            f.write(f"{task}\t{unit}\t{v:.3f}\n" if isinstance(v, float) else f"{task}\t{unit}\t{v}\n")
    print(f"{len(rows)} rows in {args.out}")


def read_night(path):
    head, vals = {}, {}
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("# "):
                k, _, v = line[2:].partition(" ")
                head[k] = v
            elif line:
                task, unit, v = line.split("\t")
                vals[(task, unit)] = float(v)
    return head, vals


def regressions(nights):
    """The rows of each task that the rule finds in `nights`, oldest first."""
    if len(nights) < base_nights + 2:
        return []
    base, (_, last1), (_, last2) = nights[-(base_nights + 2):-2], nights[-2], nights[-1]
    out = []
    for key, v2 in sorted(last2.items()):
        if key[0].startswith("tclsh ") or key not in last1:
            continue
        old = [vals[key] for _, vals in base if key in vals]
        if len(old) < base_nights:
            continue
        med = statistics.median(old)
        if med > 0 and last1[key] > med * limit and v2 > med * limit:
            out.append((key, med, last1[key], v2))
    return out


def compare(args):
    files = sorted(glob.glob(os.path.join(args.dir, "*.tsv")))
    nights = [read_night(p) for p in files]
    found = regressions(nights)
    body = []
    if found:
        good = nights[-3][0].get("commit", "")
        bad = nights[-2][0].get("commit", "")
        span = f"{good[:8]}..{bad[:8]}"
        if args.repo and good and bad:
            span = f"[{span}](https://github.com/{args.repo}/compare/{good}...{bad})"
        body.append(f"The nightly benchmarks of {os.path.basename(files[-2])[:-4]} and "
                    f"{os.path.basename(files[-1])[:-4]} are more than {round((limit - 1) * 100)} % "
                    f"above the median of the {base_nights} nights before, for these tasks:")
        body.append("")
        body.append("| Task | Unit | Median | Night 1 | Night 2 | Slower |")
        body.append("|---|---|---|---|---|---|")
        for (task, unit), med, v1, v2 in found:
            body.append(f"| `{task}` | {unit} | {med:.2f} | {v1:.2f} | {v2:.2f} | {round((min(v1, v2) / med - 1) * 100)} % |")
        body.append("")
        body.append(f"The first slow night came between the commits {span}.")
        body.append("")
        body.append("The job of .github/workflows/bench-nightly.yml writes this issue, and closes it on "
                    "the first night when the rule finds no task.")
    with open(args.out, "w") as f:
        f.write("\n".join(body) + ("\n" if body else ""))
    print(len(found))


def selftest():
    def night(day, v):
        return ({"commit": f"{day:040d}"}, {("bench/sum.tcl default", "cpu_ms"): v, ("tclsh bench/sum.tcl", "cpu_ms"): v})
    steady = [night(d, 100.0) for d in range(7)]
    assert regressions(steady + [night(7, 130.0), night(8, 100.0)]) == []
    assert regressions(steady + [night(7, 100.0), night(8, 130.0)]) == []
    found = regressions(steady + [night(7, 120.0), night(8, 125.0)])
    assert [k for k, *_ in found] == [("bench/sum.tcl default", "cpu_ms")], found
    assert regressions(steady[:6] + [night(7, 120.0), night(8, 125.0)]) == []
    print("ok: the rule of compare")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--ztcl", required=True)
    r.add_argument("--tclsh")
    r.add_argument("--out", required=True)
    c = sub.add_parser("compare")
    c.add_argument("--dir", required=True)
    c.add_argument("--repo")
    c.add_argument("--out", required=True)
    sub.add_parser("selftest")
    args = ap.parse_args()
    {"run": run, "compare": compare, "selftest": lambda _: selftest()}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
