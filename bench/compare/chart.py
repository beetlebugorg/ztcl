#!/usr/bin/env python3
"""Makes the charts of the comparison benchmarks from results.tsv.

Run: python3 -I bench/compare/chart.py [OUT_DIR [RESULTS]]

It writes FAMILY-light.svg and FAMILY-dark.svg for each task family to
OUT_DIR (default: docs/site/bench/). Each chart has one group of
horizontal bars for each task, with one bar for each language, the
fastest first. A bar is the median, and its value is at its end. The
ztcl bar has the accent color, and the other bars are gray. Each scale
is linear and starts at 0. When the largest bar is more than 5 times
the next one, the scale fits the other bars, and the largest bar ends
in a break mark with its value. It uses only the standard library of
Python.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

LANGS = [
    ("ztcl", "ztcl"),
    ("tclsh", "tclsh 8.6"),
    ("python", "Python"),
    ("go", "Go"),
    ("zig", "Zig"),
]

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


def group(y0, task, data, missing, t):
    """One task: its title, and a bar for each language, the best first."""
    out = []
    unit = next(iter(data.values()))["unit"]
    rate = unit == "req/s"
    better = "requests per second, higher is better" if rate else "wall clock ms, lower is better"
    out.append(f'<text x="0" y="{y0 + 15}" font-size="15" font-weight="600" fill="{t["fg"]}">{esc(TITLES.get(task, task))}</text>')
    out.append(f'<text x="{W}" y="{y0 + 15}" font-size="12" text-anchor="end" fill="{t["muted"]}">{better}</text>')
    langs = [k for k, _ in LANGS]
    have = sorted((k for k in langs if k in data), key=lambda k: data[k]["med"], reverse=rate)
    rows = have + [k for k in langs if k not in data and (task, k) in missing]
    vals = sorted((data[k]["med"] for k in have), reverse=True)
    top = vals[0] if vals else 1
    cut = len(vals) > 1 and vals[0] > 5 * vals[1]
    scale = vals[1] * 1.25 if cut else top
    span = W - LABEL - 8 - VALUE
    names = dict(LANGS)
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


def svg(theme, fam, title, tasks, env, missing):
    t = THEMES[theme]
    names = [k for k in TITLES if k in tasks]
    font = "Inter, system-ui, -apple-system, Segoe UI, Helvetica, Arial, sans-serif"
    runs = sorted({d["n"] for tk in tasks.values() for d in tk.values()})
    rr = "%d" % runs[0] if len(runs) == 1 else "%d to %d" % (runs[0], runs[-1])
    body, y = [], TOP
    for task in names:
        part, h = group(y, task, tasks[task], missing, t)
        body += part
        y += h
    H = y + 8
    cpu = env.get("cpu", "").split(",")[0].replace("(R)", "").replace("(TM)", "").split(" CPU @")[0]
    na = " n/a: no program for the task." if any((task, k) in missing for task in names for k, _ in LANGS) else ""
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{font}" role="img">',
           f'<title>{esc(title)}: ztcl against Tcl 8.6, Python, Go, and Zig</title>',
           f'<rect width="{W}" height="{H}" fill="{t["bg"]}"/>',
           f'<text x="0" y="20" font-size="19" font-weight="700" fill="{t["fg"]}">{esc(title)}</text>',
           f'<text x="0" y="40" font-size="12" fill="{t["muted"]}">The median of {rr} runs of the whole process. {esc(cpu)}, {esc(env.get("date", "")[:10])}.{na}</text>']
    out += body
    out.append("</svg>")
    return "\n".join(out) + "\n"


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "site", "bench")
    rows, env, missing = load(sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "results.tsv"))
    os.makedirs(out, exist_ok=True)
    for fam, title in FAMILIES:
        if fam not in rows:
            continue
        for theme in THEMES:
            path = os.path.join(out, f"{fam}-{theme}.svg")
            with open(path, "w") as f:
                f.write(svg(theme, fam, title, rows[fam], env, missing))
            print(path)


if __name__ == "__main__":
    main()
