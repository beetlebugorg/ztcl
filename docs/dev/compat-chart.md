# The compatibility chart

The front page of the site shows the results of the Tcl 8.6.16 suite as one chart. The chart has three parts:

1. A stacked bar of all tests. The width of each segment is its share of all tests.
2. A legend with the count of each result, in two groups: the tests that apply and the tests that do not apply.
3. The areas with the most open tests, and a link to the page with each area and each file.

A row above the chart gives the pass rate of the tests that apply. Another site, such as the ztk site for the Tk suite, can use the same chart with its own results and areas.

## The files

| File | What it does |
|---|---|
| `tools/dev/suite/compat.tcl` | Reads `docs/dev/suite-tests.tsv` and writes `docs/compatibility.md` and `docs/site/compat.json`. It is specific to the Tcl suite. |
| `tools/dev/suite/chart.tcl` | Takes the data of the shape below and writes the chart into an HTML page. It has no data of the Tcl suite. |
| `tools/suite/suite-areas.tsv` | The area of each test file. |
| `docs/site/site.css` | The styles of the chart: the rules under the comment "The compatibility chart". |

`./dev suite pages` writes both after a run of the suite. To write them from the logs of an earlier run:

```sh
./dev suite pages -dir DIR
```

`./dev suite pages -platforms DIR` does the same with the runs of several platforms, one folder for each ([generated.md](generated.md)). The counts are then the combined counts, and the key `run` has the version of ztcl.

## The JSON

```json
{
 "suite": "Tcl 8.6.16",
 "files": 152,
 "total": 47133,
 "applicable": 40458,
 "pass": 38813,
 "run": {"date": "2026-12-02", "commit": "c88f29e7"},
 "page": "compatibility/",
 "results": [
  {"key": "pass", "label": "Pass", "group": "pass", "count": 38813},
  {"key": "bug", "label": "Bug", "group": "open", "count": 1030},
  {"key": "internals", "label": "Tcl internals", "group": "na", "count": 3170}
 ],
 "areas": [
  {"name": "Channels", "files": 6, "applicable": 1186, "pass": 966, "open": 220,
   "counts": {"bug": 209, "feature": 4, "message": 7}}
 ]
}
```

| Field | Meaning |
|---|---|
| `suite` | The name of the suite in the text of the chart. |
| `files` | The number of test files. |
| `total` | All tests. It is the sum of the counts of `results`. |
| `applicable` | The tests that apply: `total` minus the counts of the group `na`. |
| `pass` | The tests that pass. |
| `run` | The date and the commit of the run. The chart does not show them. |
| `page` | The link of "Where the bugs are", relative to the page of the chart. |
| `results` | Each result, in the order of the bar and the legend. `key` is a word for the CSS class `cc-KEY`. `group` is `pass`, `open` (applies and does not pass), or `na` (does not apply). |
| `areas` | Each area, with the most open tests first. `open` is the sum of `counts`. The chart shows the first 5 areas with open tests. |
| `also` | The other suites, such as Tcl 9.1.0, each with `suite`, `files`, `total`, `applicable`, and `pass`. The chart has one more row of the pass rate for each. The pass rate of each suite is `pass` divided by `applicable`. |

## The markup

`tools/dev/suite/chart.tcl` replaces the lines between `<!-- compat-chart:start -->` and `<!-- compat-chart:end -->`. Put the markers in the `<tbody>` of a `table.spec`. The script writes a row of the pass rate for the suite and for each suite of `also`, then the row of the chart:

A page can also have the markers `<!-- compat-bars:start -->` and `<!-- compat-bars:end -->` in another `table.spec`. Then the rows of the pass rates go between the markers `compat-chart`, and the row of the chart goes between the markers `compat-bars`. The home page uses this: the pass rates are under the platforms, and the chart has its own group.

```html
<tr><td class="val"><b>95.9 %</b><span class="meter"><i style="width:95.9%"></i></span></td>
    <td class="what">Pass rate of the 40,458 tests that apply<small>...</small></td></tr>
<tr><td colspan="2" class="cchart-cell"><div class="cchart">
  <p class="cchart-cap">All 47,133 tests</p>
  <div class="cchart-bar" role="img" aria-label="All 47,133 tests. Pass: 38,813; ...">
    <i class="cc-pass" data-group="pass" style="flex-grow:38813"></i> ...
  </div>
  <div class="cchart-keys">
    <div class="cchart-legend" data-group="apply"><p>Apply <b>40,458</b></p><ul>
      <li><i class="cc-pass" data-group="pass"></i>Pass <b>38,813</b></li> ...</ul></div>
    <div class="cchart-legend" data-group="na"><p>Do not apply <b>6,675</b></p><ul>...</ul></div>
  </div>
  <p class="cchart-sub">Where the open tests are</p>
  <ol class="cchart-areas"><li><span>Channels</span> <b>220</b></li> ...</ol>
  <p class="cchart-more"><a href="compatibility/">Where the bugs are</a>: each area and each file</p>
</div></td></tr>
```

## Colors and access

- The CSS variables `--cc-pass`, `--cc-bug`, `--cc-feature`, `--cc-message`, and `--cc-na` have one value for the light theme and one for the dark theme. Each color has a contrast of 3:1 or more against the page color of its theme.
- A gap of 2 pixels in the page color separates two segments of the bar. A segment has a width of 3 pixels or more.
- A segment of the group `na` has stripes and an outline in `--cc-na`. A result with a key that has no variable of its own also uses `--cc-na`. Add a variable and a rule for a new open result, such as a result of the Tk suite.
- The bar has `role="img"` and an `aria-label` with each count. The legend shows the same counts as text, so the chart does not depend on color alone.
