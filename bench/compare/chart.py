#!/usr/bin/env python3
"""Makes the charts of the comparison benchmarks from results.tsv.

Run: python3 -I bench/compare/chart.py [OUT_DIR [RESULTS]]
     python3 -I bench/compare/chart.py --markdown [RESULTS]

It writes summary-light.svg and summary-dark.svg, and FAMILY-light.svg
and FAMILY-dark.svg for each task family, to OUT_DIR (default:
docs/site/bench/). With --markdown, it prints the table of
docs/performance.md and the summary lines of the home page.

The results can have more than one tclsh, as the languages tclsh8.6,
tclsh9.0, and tclsh9.1. The line `baseline` of the results names the one
that the summary compares with, the newest. An older results file has
one language `tclsh`.

The summary chart has one row for each task. The scale is the speed
against the baseline tclsh, on a log axis: the time of tclsh divided by
the time of the language, or the requests per second of the language
divided by those of tclsh. The bar is ztcl, and a gray mark is an older
tclsh, Python, Go, or Zig.

Each family chart has one group of
horizontal bars for each task, with one bar for each language, the
fastest first. A bar is the median, and its value is at its end. The
ztcl bar has the accent color, and the other bars are gray. Each scale
is linear and starts at 0. When the largest bar is more than 5 times
the next one, the scale fits the other bars, and the largest bar ends
in a break mark with its value. It uses only the standard library of
Python.
"""
import math
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

# The languages other than tclsh, in the order of the charts. langs()
# puts each tclsh of the results after ztcl.
OTHER = [("python", "Python"), ("go", "Go"), ("zig", "Zig")]

FAMILIES = [
    ("data", "Data formats"),
    ("text", "Text and strings"),
    ("sort", "Sorting"),
    ("net", "Network"),
    ("start", "Startup"),
    ("micro", "Micro benchmarks"),
]

TITLES = {
    "base64": "base64 encode and decode, 16 MB",
    "json": "JSON parse and write again, 25 MB",
    "csv": "CSV to a report, 1,000,000 rows",
    "weblog": "Web log, 200,000 lines: a regex, counts by status and path",
    "wordfreq": "Word frequency, 20 MB of text",
    "strfmt": "Build a string of 1,000,000 formatted lines",
    "template": "Render an HTML table of 100,000 rows",
    "sort_int": "Read and sort 1,000,000 integers",
    "sort_str": "Read and sort 1,000,000 strings",
    "http": "HTTP/1.1 server, one thread, one keep-alive connection",
    "tls": "20 TLS 1.3 handshakes, 1 MiB each",
    "hello": "Hello world: start, print, exit",
    "fib": "Micro: recursive fib(30)",
    "nbody": "Micro: n-body, 50,000 steps",
}

THEMES = {
    "light": {"bg": "#f8f4ea", "fg": "#2a2721", "muted": "#5c574d", "ztcl": "#1f3a6e", "bar": "#c3baa6"},
    "dark": {"bg": "#1a1915", "fg": "#e4ddcd", "muted": "#9d9687", "ztcl": "#a9c1ee", "bar": "#57514a"},
}

W = 720
LABEL = 84
VALUE = 76
BAR = 15
ROW = 21
HEAD = 26
GAP = 18
TOP = 58

# The short names of the tasks, for the summary chart and the table.
SHORT = {
    "base64": "base64, 16 MiB",
    "json": "JSON, 25 MB",
    "csv": "CSV, 1,000,000 rows",
    "weblog": "Web log regex",
    "wordfreq": "Word frequency",
    "strfmt": "Format 1,000,000 lines",
    "template": "HTML template",
    "sort_int": "Sort integers",
    "sort_str": "Sort strings",
    "http": "HTTP server",
    "tls": "20 TLS 1.3 connections",
    "hello": "Hello world",
    "fib": "Micro: fib(30)",
    "nbody": "Micro: n-body",
}

# The tasks that the summary lines count as real-world tasks.
REAL = ["base64", "json", "csv", "weblog", "wordfreq", "strfmt", "template",
        "sort_int", "sort_str", "http", "tls"]

# The marks of the other languages on the summary chart. marks() adds
# a triangle for each older tclsh, up and down in turn.
MARKS = [("python", "Python", "circle"), ("go", "Go", "diamond"), ("zig", "Zig", "square")]


def tclshs(env, rows):
    """Gives the tclsh languages of the results, the oldest first, as
    (language, label). The label has the version, such as tclsh 9.1."""
    have = {l for fam in rows.values() for task in fam.values() for l in task}
    out = []
    for k, v in env.items():
        if k.startswith("tclsh") and k in have:
            level = v.split(",")[0].strip()
            name = k[5:] or ".".join(level.split(".")[:2])
            nums = [int(x) for x in re.findall(r"[0-9]+", level)]
            out.append((nums, k, "tclsh " + name))
    return [(k, label) for _, k, label in sorted(out)]


def langs(env, rows):
    """Gives each language of the charts as (language, label), in order."""
    return [("ztcl", "ztcl")] + tclshs(env, rows) + OTHER


def baseline(env, rows):
    """Gives the tclsh that the speeds compare with, and its label."""
    ts = tclshs(env, rows)
    names = dict(ts)
    k = env.get("baseline") or (ts[-1][0] if ts else "tclsh")
    return k, names.get(k, "tclsh")


def marks(env, rows):
    """The marks of the summary chart: each older tclsh, then MARKS."""
    base = baseline(env, rows)[0]
    old = [(k, label) for k, label in tclshs(env, rows) if k != base]
    shapes = ["triangle", "down"]
    return [(k, label, shapes[i % 2]) for i, (k, label) in enumerate(old)] + MARKS


def load(path):
    rows, env, missing = {}, {}, {}
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("# missing\t"):
                _, task, lang, why = line.split("\t")
                missing[(task, lang)] = why
            elif line.startswith("# ") and "\t" in line:
                k, v = line[2:].split("\t", 1)
                env[k] = v
            elif line and not line.startswith("#") and not line.startswith("task\t"):
                task, fam, lang, unit, med, q1, q3, lo, hi, n = line.split("\t")
                rows.setdefault(fam, {}).setdefault(task, {})[lang] = {
                    "unit": unit, "med": float(med), "q1": float(q1), "q3": float(q3), "n": int(n)}
    return rows, env, missing


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def fmt(v):
    if v >= 100:
        return "{:,}".format(int(round(v)))
    if v >= 10:
        return "%.1f" % v
    return "%.2f" % v


def group(y0, task, data, missing, t, order):
    """One task: its title, and a bar for each language, the best first."""
    out = []
    unit = next(iter(data.values()))["unit"]
    rate = unit == "req/s"
    better = "requests per second, higher is better" if rate else "wall clock ms, lower is better"
    out.append(f'<text x="0" y="{y0 + 15}" font-size="15" font-weight="600" fill="{t["fg"]}">{esc(TITLES.get(task, task))}</text>')
    out.append(f'<text x="{W}" y="{y0 + 15}" font-size="12" text-anchor="end" fill="{t["muted"]}">{better}</text>')
    keys = [k for k, _ in order]
    have = sorted((k for k in keys if k in data), key=lambda k: data[k]["med"], reverse=rate)
    rows = have + [k for k in keys if k not in data and (task, k) in missing]
    vals = sorted((data[k]["med"] for k in have), reverse=True)
    top = vals[0] if vals else 1
    cut = len(vals) > 1 and vals[0] > 5 * vals[1]
    scale = vals[1] * 1.25 if cut else top
    span = W - LABEL - 8 - VALUE
    names = dict(order)
    for i, k in enumerate(rows):
        y = y0 + HEAD + i * ROW
        mine = k == "ztcl"
        out.append(f'<text x="{LABEL}" y="{y + BAR - 3}" font-size="13" text-anchor="end" font-weight="{600 if mine else 400}" fill="{t["fg"] if mine else t["muted"]}">{esc(names[k])}</text>')
        if k not in data:
            out.append(f'<text x="{LABEL + 8}" y="{y + BAR - 3}" font-size="12" fill="{t["muted"]}">n/a</text>')
            continue
        v = data[k]["med"]
        w = max(2.0, min(v / scale, 1.0) * span)
        color = t["ztcl"] if mine else t["bar"]
        out.append(f'<rect x="{LABEL + 8}" y="{y}" width="{w:.1f}" height="{BAR}" fill="{color}"/>')
        if v > scale:
            bx = LABEL + 8 + w - 14
            out.append(f'<path d="M{bx:.1f} {y + BAR + 1} l5 {-BAR - 2} M{bx + 5:.1f} {y + BAR + 1} l5 {-BAR - 2}" stroke="{t["bg"]}" stroke-width="2.5"/>')
        label = ("{:,}".format(int(round(v))) + " req/s") if rate else fmt(v) + " ms"
        out.append(f'<text x="{LABEL + 14 + w:.1f}" y="{y + BAR - 3}" font-size="12" font-weight="{600 if mine else 400}" fill="{t["fg"] if mine else t["muted"]}">{label}</text>')
    return out, HEAD + len(rows) * ROW + GAP


def svg(theme, fam, title, tasks, env, missing, rows_all):
    t = THEMES[theme]
    order = langs(env, rows_all)
    names = [k for k in TITLES if k in tasks]
    font = "Inter, system-ui, -apple-system, Segoe UI, Helvetica, Arial, sans-serif"
    runs = sorted({d["n"] for tk in tasks.values() for d in tk.values()})
    rr = "%d" % runs[0] if len(runs) == 1 else "%d to %d" % (runs[0], runs[-1])
    body, y = [], TOP
    for task in names:
        part, h = group(y, task, tasks[task], missing, t, order)
        body += part
        y += h
    H = y + 8
    cpu = env.get("cpu", "").split(",")[0].replace("(R)", "").replace("(TM)", "").split(" CPU @")[0]
    na = " n/a: no program for the task." if any((task, k) in missing for task in names for k, _ in order) else ""
    ts = [label for _, label in tclshs(env, rows_all)]
    against = ", ".join(ts + [label for _, label in OTHER[:-1]]) + ", and " + OTHER[-1][1]
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{font}" role="img">',
           f'<title>{esc(title)}: ztcl against {esc(against)}</title>',
           f'<rect width="{W}" height="{H}" fill="{t["bg"]}"/>',
           f'<text x="0" y="20" font-size="19" font-weight="700" fill="{t["fg"]}">{esc(title)}</text>',
           f'<text x="0" y="40" font-size="12" fill="{t["muted"]}">The median of {rr} runs of the whole process. {esc(cpu)}, {esc(env.get("date", "")[:10])}.{na}</text>']
    out += body
    out.append("</svg>")
    return "\n".join(out) + "\n"


def speedup(task, data, lang, base):
    """Gives the speed of LANG against the tclsh BASE, or None."""
    a, b = data.get(lang), data.get(base)
    if a is None or b is None:
        return None
    if a["unit"] == "req/s":
        return a["med"] / b["med"]
    return b["med"] / a["med"]


def log_ticks(lo, hi):
    """Gives the 1-2-5 ticks from just under LO to just over HI."""
    seq = [m * 10.0 ** e for e in range(math.floor(math.log10(lo)) - 1, math.ceil(math.log10(hi)) + 2) for m in (1, 2, 5)]
    a = max(v for v in seq if v <= lo)
    b = min(v for v in seq if v >= hi)
    return [v for v in seq if a <= v <= b]


def ratio(v):
    if v >= 100:
        return "%d×" % round(v)
    return ("%.1f" % v) + "×"


def mark(shape, x, y, r):
    if shape == "circle":
        return f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r}"'
    if shape == "triangle":
        return f'<path d="M{x:.1f} {y - r - 1:.1f}L{x + r + 1:.1f} {y + r:.1f}L{x - r - 1:.1f} {y + r:.1f}Z"'
    if shape == "down":
        return f'<path d="M{x:.1f} {y + r + 1:.1f}L{x + r + 1:.1f} {y - r:.1f}L{x - r - 1:.1f} {y - r:.1f}Z"'
    if shape == "diamond":
        return f'<path d="M{x:.1f} {y - r - 1:.1f}L{x + r + 1:.1f} {y:.1f}L{x:.1f} {y + r + 1:.1f}L{x - r - 1:.1f} {y:.1f}Z"'
    return f'<rect x="{x - r:.1f}" y="{y - r:.1f}" width="{2 * r}" height="{2 * r}"'


def summary_svg(theme, rows, env, missing):
    """The summary chart: one row for each task, the speed against tclsh."""
    t = THEMES[theme]
    base, blabel = baseline(env, rows)
    ms = marks(env, rows)
    tasks = {}
    for fam in rows.values():
        tasks.update(fam)
    names = [k for k in TITLES if k in tasks]
    vals = [speedup(k, tasks[k], l, base) for k in names for l in ["ztcl"] + [m[0] for m in ms]]
    vals = [v for v in vals if v] + [1.0]
    ticks = log_ticks(min(vals), max(vals))
    lx, rx = 170, W - 60
    def px(v):
        return lx + (rx - lx) * (math.log10(v) - math.log10(ticks[0])) / (math.log10(ticks[-1]) - math.log10(ticks[0]))
    top = TOP + 50
    bottom = top + len(names) * ROW
    H = bottom + 50
    font = "Inter, system-ui, -apple-system, Segoe UI, Helvetica, Arial, sans-serif"
    runs = sorted({d["n"] for k in names for d in tasks[k].values()})
    rr = "%d" % runs[0] if len(runs) == 1 else "%d to %d" % (runs[0], runs[-1])
    cpu = env.get("cpu", "").split(",")[0].replace("(R)", "").replace("(TM)", "").split(" CPU @")[0]
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{font}" role="img">',
           f'<title>The speed of ztcl and the other languages against {esc(blabel)} on each task</title>',
           f'<rect width="{W}" height="{H}" fill="{t["bg"]}"/>',
           f'<text x="0" y="20" font-size="19" font-weight="700" fill="{t["fg"]}">Speed against {esc(blabel)}</text>',
           f'<text x="0" y="40" font-size="12" fill="{t["muted"]}">Times as fast as {esc(blabel)}, on a log scale. To the right is faster. The median of {rr} runs. {esc(cpu)}, {esc(env.get("date", "")[:10])}.</text>']
    # The legend.
    ly = TOP + 8
    out.append(f'<rect x="0" y="{ly - 10}" width="22" height="{BAR - 4}" fill="{t["ztcl"]}"/>')
    out.append(f'<text x="28" y="{ly}" font-size="13" font-weight="600" fill="{t["fg"]}">ztcl</text>')
    x = 70
    for lang, label, shape in ms:
        out.append(mark(shape, x + 4, ly - 4, 4) + f' fill="{t["muted"]}"/>')
        out.append(f'<text x="{x + 13}" y="{ly}" font-size="13" fill="{t["muted"]}">{label}</text>')
        x += 26 + 7 * len(label)
    out.append(f'<line x1="{x + 4}" y1="{ly - 11}" x2="{x + 4}" y2="{ly + 2}" stroke="{t["fg"]}" stroke-width="1.5"/>')
    out.append(f'<text x="{x + 12}" y="{ly}" font-size="13" fill="{t["muted"]}">{esc(blabel)}, 1×</text>')
    for v in ticks:
        xx = px(v)
        out.append(f'<line x1="{xx:.1f}" y1="{top - 4}" x2="{xx:.1f}" y2="{bottom}" stroke="{t["bar"]}" stroke-width="1" stroke-opacity="0.6"/>')
        out.append(f'<text x="{xx:.1f}" y="{top - 9}" font-size="11" text-anchor="middle" fill="{t["muted"]}">{"%g" % v}×</text>')
    for i, k in enumerate(names):
        y = top + i * ROW + ROW / 2
        out.append(f'<text x="{lx - 10}" y="{y + 4:.1f}" font-size="13" text-anchor="end" fill="{t["fg"]}">{esc(SHORT.get(k, k))}</text>')
        r = speedup(k, tasks[k], "ztcl", base)
        if r is None:
            why = "tclsh n/a" if (k, base) in missing or base not in tasks[k] else "ztcl n/a"
            out.append(f'<text x="{px(1) + 6:.1f}" y="{y + 4:.1f}" font-size="12" fill="{t["muted"]}">{why}</text>')
            continue
        x0, x1 = sorted((px(1), px(r)))
        out.append(f'<rect x="{x0:.1f}" y="{y - BAR / 2:.1f}" width="{max(x1 - x0, 2):.1f}" height="{BAR}" fill="{t["ztcl"]}"/>')
        for lang, label, shape in ms:
            v = speedup(k, tasks[k], lang, base)
            if v:
                out.append(mark(shape, px(v), y, 4) + f' fill="{t["muted"]}" stroke="{t["bg"]}" stroke-width="1.5"/>')
        out.append(f'<text x="{rx + 10}" y="{y + 4:.1f}" font-size="12" font-weight="600" fill="{t["fg"]}">{ratio(r)}</text>')
    out.append(f'<line x1="{px(1):.1f}" y1="{top - 4}" x2="{px(1):.1f}" y2="{bottom}" stroke="{t["fg"]}" stroke-width="1.5"/>')
    out.append(f'<text x="0" y="{bottom + 24}" font-size="12" fill="{t["muted"]}">The number at the right is ztcl against {esc(blabel)}. The family charts have the times. Data: bench/compare/results.tsv.</text>')
    out.append("</svg>")
    return "\n".join(out) + "\n"


def compare(a, b, unit):
    """Gives 1 when A is faster than B, -1 when slower, and 0 when their
    interquartile ranges overlap."""
    if a["q3"] >= b["q1"] and b["q3"] >= a["q1"]:
        return 0
    faster = a["med"] > b["med"] if unit == "req/s" else a["med"] < b["med"]
    return 1 if faster else -1


def markdown(rows, env, missing):
    """Prints the table of docs/performance.md and the summary lines."""
    tasks = {}
    for fam in rows.values():
        tasks.update(fam)
    names = [k for k in TITLES if k in tasks]
    base, blabel = baseline(env, rows)
    ts = tclshs(env, rows)
    head = ["Task", "ztcl"] + [label for _, label in ts] + ["ztcl vs " + blabel, "Python", "Go", "Zig"]
    print("| " + " | ".join(head) + " |")
    print("|---|" + "---:|" * (len(head) - 1))
    for k in names:
        d = tasks[k]
        unit = next(iter(d.values()))["unit"]
        cell = lambda l: fmt(d[l]["med"]) if l in d else "n/a"
        r = speedup(k, d, "ztcl", base)
        name = SHORT.get(k, k) + (", requests/s" if unit == "req/s" else "")
        cells = [name, cell("ztcl")] + [cell(l) for l, _ in ts] + [("**%s**" % ratio(r)) if r else "n/a",
                                                                  cell("python"), cell("go"), cell("zig")]
        print("| " + " | ".join(cells) + " |")
    print()
    real = [k for k in REAL if k in tasks and "ztcl" in tasks[k]]
    def count(lang):
        n = [compare(tasks[k]["ztcl"], tasks[k][lang], tasks[k]["ztcl"]["unit"]) for k in real if lang in tasks[k]]
        return n.count(1), n.count(-1), n.count(0), len(n)
    rs = [(speedup(k, tasks[k], "ztcl", base), k) for k in real if speedup(k, tasks[k], "ztcl", base)]
    w, l, e, n = count(base)
    med = statistics.median(r for r, _ in rs) if rs else 0
    hi, lo = max(rs), min(rs)
    print("- **Against " + blabel + ":** faster on %d of %d real-world tasks, %s at the median, from %s (%s) to %s (%s)."
          % (w, n, ratio(med), ratio(lo[0]), SHORT[lo[1]], ratio(hi[0]), SHORT[hi[1]]))
    for lang, label, _ in marks(env, rows):
        w, l, e, n = count(lang)
        tie = ", with overlap on %d" % e if e else ""
        print("- **Against %s:** ztcl is faster on %d of %d and slower on %d%s." % (label, w, n, l, tie))
    runs = sorted({d["n"] for k in names for d in tasks[k].values()})
    rr = "%d" % runs[0] if len(runs) == 1 else "%d to %d" % (runs[0], runs[-1])
    print("- %s, %s, the median of %s %s of each program." % (
        env.get("cpu", "").split(",")[0], env.get("date", "")[:10], rr, "run" if rr == "1" else "runs"))


def main():
    if sys.argv[1:2] == ["--markdown"]:
        markdown(*load(sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "results.tsv")))
        return
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "site", "bench")
    rows, env, missing = load(sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "results.tsv"))
    os.makedirs(out, exist_ok=True)
    for theme in THEMES:
        path = os.path.join(out, f"summary-{theme}.svg")
        with open(path, "w") as f:
            f.write(summary_svg(theme, rows, env, missing))
        print(path)
    for fam, title in FAMILIES:
        if fam not in rows:
            continue
        for theme in THEMES:
            path = os.path.join(out, f"{fam}-{theme}.svg")
            with open(path, "w") as f:
                f.write(svg(theme, fam, title, rows[fam], env, missing, rows))
            print(path)


if __name__ == "__main__":
    main()
