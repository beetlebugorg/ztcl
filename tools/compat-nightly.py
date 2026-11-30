#!/usr/bin/env python3
# The nightly counts of the Tcl suites, for the job compat-nightly of
# .github/workflows/bench-nightly.yml.
#
#   python3 -I tools/compat-nightly.py collect --out FILE TAG:MODE:FILES.tsv ...
#   python3 -I tools/compat-nightly.py compare --dir DIR --out FILE
#
# `collect` reads the `-o` files of tools/suite.sh, one for each Tcl tag
# and mode (interp or jit), and writes one TSV file for the night: lines
# of `# key value`, then `tag<TAB>mode<TAB>file<TAB>pass<TAB>fail<TAB>skip`,
# with a line of the file `TOTAL` for each tag and mode.
#
# `compare` reads the files of DIR in the order of their names and
# writes the body of the issue to FILE when the last night passes fewer
# tests than the night before in a file of a tag and a mode that both
# nights ran. The counts do not depend on the machine, so one night is
# enough. It prints the count of such files; FILE is empty when it is 0.
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import datetime
import glob
import os
import subprocess
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def read_suite(path):
    """The pass, fail, and skip counts of each file of a `-o` file."""
    out = {}
    with open(path) as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 4 and parts[1] != "skipped" and parts[1].isdigit():
                out[parts[0]] = (int(parts[1]), int(parts[2]), int(parts[3]))
    return out


def collect(args):
    rows = []
    for spec in args.files:
        tag, mode, path = spec.split(":", 2)
        counts = read_suite(path)
        for name, (p, f, s) in sorted(counts.items()):
            rows.append((tag, mode, name, p, f, s))
        total = [sum(c[i] for c in counts.values()) for i in range(3)]
        rows.append((tag, mode, "TOTAL", *total))
    commit = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, capture_output=True, text=True, check=False).stdout.strip()
    with open(args.out, "w") as f:
        f.write(f"# commit {commit}\n")
        f.write(f"# date {datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}\n")
        for r in rows:
            f.write("\t".join(str(x) for x in r) + "\n")
    for r in rows:
        if r[2] == "TOTAL":
            print(f"{r[0]} {r[1]}: pass {r[3]} fail {r[4]} skip {r[5]}")


def read_night(path):
    head, vals = {}, {}
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("# "):
                k, _, v = line[2:].partition(" ")
                head[k] = v
            elif line:
                tag, mode, name, p, fl, s = line.split("\t")
                vals[(tag, mode, name)] = (int(p), int(fl), int(s))
    return head, vals


def drops(before, after):
    """The keys whose pass count fell. A key of `before` that `after`
    lacks, in a tag and a mode that `after` ran, counts as 0."""
    ran = {(t, m) for t, m, _ in after}
    out = []
    for key, (p, _, _) in sorted(before.items()):
        if (key[0], key[1]) not in ran:
            continue
        q = after.get(key, (0, 0, 0))[0]
        if q < p:
            out.append((key, p, q))
    return out


def compare(args):
    files = sorted(glob.glob(os.path.join(args.dir, "*.tsv")))
    body = []
    found = []
    if len(files) >= 2:
        (h1, v1), (h2, v2) = read_night(files[-2]), read_night(files[-1])
        found = drops(v1, v2)
        if found:
            n1, n2 = os.path.basename(files[-2])[:-4], os.path.basename(files[-1])[:-4]
            body.append(f"The Tcl suites of {n2} pass fewer tests than those of {n1}:")
            body.append("")
            body.append("| Tag | Mode | File | Before | Now |")
            body.append("|---|---|---|---|---|")
            for (tag, mode, name), p, q in found:
                body.append(f"| {tag} | {mode} | `{name}` | {p} | {q} |")
            body.append("")
            body.append(f"The commits: {h1.get('commit', '')[:8]}..{h2.get('commit', '')[:8]}.")
            body.append("")
            body.append("The job compat-nightly of .github/workflows/bench-nightly.yml writes this issue, "
                        "and closes it on the first night with no drop.")
    with open(args.out, "w") as f:
        f.write("\n".join(body) + ("\n" if body else ""))
    print(len(found))


def selftest():
    a = {("core-9-1-0", "interp", "expr.test"): (10, 1, 0), ("core-9-1-0", "interp", "TOTAL"): (10, 1, 0)}
    assert drops(a, a) == []
    b = {("core-9-1-0", "interp", "expr.test"): (9, 2, 0), ("core-9-1-0", "interp", "TOTAL"): (9, 2, 0)}
    assert [k[2] for k, *_ in drops(a, b)] == ["TOTAL", "expr.test"]
    # A file that went missing counts as 0; a tag that did not run is no drop.
    c = {("core-9-1-0", "interp", "TOTAL"): (10, 1, 0)}
    assert [k[2] for k, *_ in drops(a, c)] == ["expr.test"]
    assert drops(a, {("core-8-6-17", "interp", "TOTAL"): (1, 0, 0)}) == []
    print("ok: the rule of compare")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("collect")
    c.add_argument("--out", required=True)
    c.add_argument("files", nargs="+")
    d = sub.add_parser("compare")
    d.add_argument("--dir", required=True)
    d.add_argument("--out", required=True)
    sub.add_parser("selftest")
    args = ap.parse_args()
    {"collect": collect, "compare": compare, "selftest": lambda _: selftest()}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
