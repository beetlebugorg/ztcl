#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Writes docs/compatibility.md and docs/site/compat.json from the suite results.

    python3 -I tools/compat-md.py

tools/suite-run.sh runs this script after tools/suite-md.py.

The input is docs/dev/suite-tests.tsv: one line for each test that ran,
with its result and its bucket. A test that did not run because its
file stopped early has no line. Its count is the test count of
tools/suite-scope.tsv minus the lines of the file, and the first rule
of kind `unreached` or `*` in tools/suite-buckets.tsv gives its bucket.

Each test goes into one result: pass, one of the open buckets (bug,
feature, message, untriaged), or one of the buckets that do not apply
(internals, tcl, platform, design). tools/suite-areas.tsv gives the
area of each file. The page has the totals, the results, the open
tests by area, and the open tests by file. The JSON has the same
counts in the shape of docs/dev/compat-chart.md, for
tools/compat-chart.py.
"""
import fnmatch
import json
import os
import re
import sys

here = os.path.dirname(os.path.abspath(__file__))
top = os.path.dirname(here)

# Key, label, group, meaning. The order is the order of the chart.
RESULTS = [
    ("pass", "Pass", "pass", "The test passes."),
    ("bug", "Bug", "open", "A bug in ztcl."),
    ("feature", "Missing feature", "open", "ztcl does not have the command or the option yet."),
    ("message", "Message differs", "open", "The error message or the `-errorcode` differs from Tcl."),
    ("untriaged", "Not triaged", "open", "No rule of `tools/suite-buckets.tsv` matches the test yet."),
    ("internals", "Tcl internals", "na", "The test needs a C test command or the memory debugger of the Tcl test binary."),
    ("tcl", "Skipped by tclsh too", "na", "tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`."),
    ("platform", "Other platform", "na", "The test is for Windows or macOS, or needs a property of the host."),
    ("design", "Absent by design", "na", "The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler."),
]
OPEN = [k for k, _, g, _ in RESULTS if g == "open"]
NA = [k for k, _, g, _ in RESULTS if g == "na"]
LABEL = {k: l for k, l, _, _ in RESULTS}
ISSUES = "https://github.com/beetlebugorg/ztcl/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22area%3A%20Compatibility%22"
fmt = "{:,}".format


def rows(name):
    with open(os.path.join(top, name), errors="replace") as f:
        for line in f:
            if line.strip() and not line.startswith("#"):
                yield line.rstrip("\n").split("\t")


def unreached_bucket(rules, fname):
    for kind, glob, rx, bucket, _ in rules:
        if kind in ("unreached", "*") and fnmatch.fnmatchcase(f"{fname}/*", glob) and not rx:
            return bucket
    return "untriaged"


def pct(a, b):
    return f"{100.0 * a / b:.1f} %" if b else "-"


def main():
    rules = [c for c in rows("tools/suite-buckets.tsv") if len(c) == 5]
    area = {c[0]: c[1] for c in rows("tools/suite-areas.tsv")}
    scope = {c[0]: int(c[2]) for c in rows("tools/suite-scope.tsv")}
    per = {f: {k: 0 for k, _, _, _ in RESULTS} for f in scope}
    for c in rows("docs/dev/suite-tests.tsv"):
        fname, result, bucket = c[0], c[2], c[4]
        per.setdefault(fname, {k: 0 for k, _, _, _ in RESULTS})
        per[fname]["pass" if result == "pass" else bucket or "untriaged"] += 1
    for fname, n in scope.items():
        ran = sum(per[fname].values())
        if n > ran:
            per[fname][unreached_bucket(rules, fname)] += n - ran
    missing = sorted(set(per) - set(area))
    if missing:
        sys.exit(f"tools/suite-areas.tsv has no area for {', '.join(missing)}")

    tot = {k: sum(c[k] for c in per.values()) for k, _, _, _ in RESULTS}
    total = sum(tot.values())
    na = sum(tot[k] for k in NA)
    applicable = total - na
    opened = sum(tot[k] for k in OPEN)

    def summary(c):
        app = c["pass"] + sum(c[k] for k in OPEN)
        return app, sum(c[k] for k in OPEN)

    areas = {}
    for fname, c in per.items():
        a = areas.setdefault(area[fname], {"files": 0, **{k: 0 for k, _, _, _ in RESULTS}})
        a["files"] += 1
        for k, v in c.items():
            a[k] += v
    area_rows = sorted(areas.items(), key=lambda t: (-summary(t[1])[1], t[0]))
    file_rows = sorted(per.items(), key=lambda t: (-summary(t[1])[1], t[0]))
    used = [k for k in OPEN if tot[k] or k != "untriaged"]

    run = {}
    with open(os.path.join(top, "docs/dev/suite.md")) as f:
        m = re.search(r"Run on (\S+) at commit `([0-9a-f]+)`", f.read())
        if m:
            run = {"date": m.group(1), "commit": m.group(2)}

    data = {
        "suite": "Tcl 8.6.16",
        "files": len(per),
        "total": total,
        "applicable": applicable,
        "pass": tot["pass"],
        "run": run,
        "page": "compatibility/",
        "results": [{"key": k, "label": l, "group": g, "count": tot[k]}
                    for k, l, g, _ in RESULTS if tot[k] or k != "untriaged"],
        "areas": [{"name": n, "files": a["files"], "applicable": summary(a)[0], "pass": a["pass"],
                   "open": summary(a)[1], "counts": {k: a[k] for k in used}}
                  for n, a in area_rows],
    }
    with open(os.path.join(top, "docs/site/compat.json"), "w") as f:
        json.dump(data, f, indent=1)
        f.write("\n")

    out = []
    w = out.append
    w("# Compatibility")
    w("")
    when = f" The run is from {run['date']}, at commit `{run['commit']}`." if run else ""
    w(f"ztcl runs the test suite of Tcl 8.6.16: {len(per)} files with {fmt(total)} tests.{when} "
      f"{fmt(na)} of the tests do not apply to ztcl. "
      f"Of the {fmt(applicable)} tests that apply, {fmt(tot['pass'])} pass ({pct(tot['pass'], applicable)}) and {fmt(opened)} are open.")
    w("")
    w("A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.")
    w("")
    w("## Totals")
    w("")
    w("| Tests | Count | Share of all tests |")
    w("|---|--:|--:|")
    w(f"| All tests | {fmt(total)} | 100 % |")
    w(f"| Tests that apply | {fmt(applicable)} | {pct(applicable, total)} |")
    w(f"| Pass | {fmt(tot['pass'])} | {pct(tot['pass'], total)} |")
    w(f"| Open | {fmt(opened)} | {pct(opened, total)} |")
    w(f"| Do not apply | {fmt(na)} | {pct(na, total)} |")
    w("")
    w("## What each result means")
    w("")
    w("| Result | Applies | Meaning | Tests |")
    w("|---|---|---|--:|")
    for k, l, g, m in RESULTS:
        if tot[k] or k != "untriaged":
            w(f"| {l} | {'No' if g == 'na' else 'Yes'} | {m} | {fmt(tot[k])} |")
    w("")
    w("## Open tests by area")
    w("")
    w("Each test file has one area in `tools/suite-areas.tsv`. The table has the areas with the most open tests first.")
    w("")
    w("| Area | Files | Apply | Pass | " + " | ".join(LABEL[k] for k in used) + " | Pass % |")
    w("|---|--:|--:|--:|" + "--:|" * len(used) + "--:|")
    for n, a in area_rows:
        app, _ = summary(a)
        w(f"| {n} | {a['files']} | {fmt(app)} | {fmt(a['pass'])} | " + " | ".join(fmt(a[k]) for k in used) + f" | {pct(a['pass'], app)} |")
    w("")
    w("## Open tests by file")
    w("")
    w("The table has the files with the most open tests first. A file with no test that applies has a dash in the column Pass %.")
    w("")
    w("| File | Area | Apply | Pass | " + " | ".join(LABEL[k] for k in used) + " | Pass % |")
    w("|---|---|--:|--:|" + "--:|" * len(used) + "--:|")
    for fname, c in file_rows:
        app, _ = summary(c)
        w(f"| `{fname}` | {area[fname]} | {fmt(app)} | {fmt(c['pass'])} | " + " | ".join(fmt(c[k]) for k in used) + f" | {pct(c['pass'], app)} |")
    w("")
    w("## Each test")
    w("")
    w("[The suite results](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite.md) list each test that does not pass, with its result and the rule of its bucket. [suite-tests.tsv](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite-tests.tsv) has one line for each test.")
    w("")
    w(f"The [issues with the label `area: Compatibility`]({ISSUES}) track the work on the open tests.")
    w("")
    w("## Run the suite")
    w("")
    w("The repository has no copy of the tests. `tools/suite.sh` fetches the Tcl source at the tag `core-8-6-16`. Build the suite runner, then run all files:")
    w("")
    w("```sh")
    w("zig build -Doptimize=ReleaseSafe suite-runner")
    w("tools/suite.sh -a -r zig-out/bin/ztcl-suite")
    w("```")
    w("")
    w("To make this page again, run `tools/suite-run.sh`. It runs the suite with and without the JIT, and then runs `tools/suite-md.py` and `tools/compat-md.py`.")
    with open(os.path.join(top, "docs/compatibility.md"), "w") as f:
        f.write("\n".join(out) + "\n")


main()
