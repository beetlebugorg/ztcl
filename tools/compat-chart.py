#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Writes the compatibility chart of a test suite into an HTML page.

    python3 -I tools/compat-chart.py docs/site/compat.json docs/site/index.html

The JSON has the counts of the suite (docs/dev/compat-chart.md has its
shape). The script replaces the lines between the markers
`<!-- compat-chart:start -->` and `<!-- compat-chart:end -->` of the
page with two rows of a `table.spec`: the pass rate of the tests that
apply, and the chart. The chart is a stacked bar of all tests, a legend
with the count of each result, and the areas with the most open tests.

The width of each segment of the bar is its share of all tests. The
classes and the data-group attributes select the colors in site.css.
The bar has an aria-label with each count, and the legend shows the
same counts as text.
"""
import html
import json
import sys

START, END = "<!-- compat-chart:start -->", "<!-- compat-chart:end -->"
AREAS = 5
fmt = "{:,}".format


def render(d):
    total, app, passed = d["total"], d["applicable"], d["pass"]
    na = total - app
    rate = 100.0 * passed / app if app else 0.0
    res = d["results"]
    esc = html.escape
    say = "; ".join(f"{r['label']}: {fmt(r['count'])}" for r in res)
    out = [
        f'<tr><td class="val"><b>{rate:.1f} %</b><span class="meter"><i style="width:{rate:.1f}%"></i></span></td>'
        f'<td class="what">Pass rate of the {fmt(app)} tests that apply'
        f'<small>{fmt(passed)} of all {fmt(total)} tests of the {esc(d["suite"])} suite pass. {fmt(na)} tests do not apply.</small></td></tr>',
        '<tr><td colspan="2" class="cchart-cell"><div class="cchart">',
        f'<p class="cchart-cap">All {fmt(total)} tests</p>',
        f'<div class="cchart-bar" role="img" aria-label="All {fmt(total)} tests. {esc(say)}.">'
        + "".join(f'<i class="cc-{esc(r["key"])}" data-group="{esc(r["group"])}" style="flex-grow:{r["count"]}"></i>' for r in res if r["count"])
        + "</div>",
        '<div class="cchart-keys">',
    ]
    for group, head, count in (("apply", "Apply", app), ("na", "Do not apply", na)):
        items = [r for r in res if (r["group"] == "na") == (group == "na")]
        out.append(f'<div class="cchart-legend" data-group="{group}"><p>{head} <b>{fmt(count)}</b></p><ul>'
                   + "".join(f'<li><i class="cc-{esc(r["key"])}" data-group="{esc(r["group"])}"></i>{esc(r["label"])} <b>{fmt(r["count"])}</b></li>' for r in items)
                   + "</ul></div>")
    out.append("</div>")
    areas = [a for a in d.get("areas", []) if a["open"]][:AREAS]
    if areas:
        out.append('<p class="cchart-sub">Where the open tests are</p><ol class="cchart-areas">'
                   + "".join(f'<li><span>{esc(a["name"])}</span> <b>{fmt(a["open"])}</b></li>' for a in areas)
                   + "</ol>")
    out.append(f'<p class="cchart-more"><a href="{esc(d["page"])}">Where the bugs are</a>: each area and each file</p>')
    out.append("</div></td></tr>")
    return "\n".join(out)


def main():
    data_path, page = sys.argv[1], sys.argv[2]
    with open(data_path) as f:
        d = json.load(f)
    with open(page) as f:
        text = f.read()
    a, b = text.find(START), text.find(END)
    if a < 0 or b < a:
        sys.exit(f"{page}: no {START} ... {END}")
    a += len(START)
    with open(page, "w") as f:
        f.write(text[:a] + "\n" + render(d) + "\n" + text[b:])


main()
