# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev report: the pictures and the summary of a run of ./dev check
# (docs/dev/dev-tool.md). It runs tools/dev/panel/report.tcl in ztk
# --headless, which draws with the code of the panel:
#
#   OUT/panel.png         the panel with the results of the run
#   OUT/checks/NAME.png   a card for each check: its state, its cases, and
#                         a graph of each metric over the last runs
#   OUT/shots/NAME/...    the pictures that the checks took
#   OUT/summary.md        the summary: the totals, the failures with their
#                         signatures, a table with a sparkline of each
#                         metric, and the cards
#
#   ./dev report                          the newest run, to .dev/report
#   ./dev report -run ID -out DIR -base URL
#
# -base is the URL of OUT where a page shows the summary, such as the
# pages of a CI run. With no -base, the summary links the files by their
# relative paths.

dev::command report "Draw the pictures and write the summary of a run."

dev::sub report "" {
    Draw the cards of the checks of a run and write its summary.
} {
    -run  "" "the ID of the run (default: the newest)"
    -out  "" "the folder of the report (default: .dev/report)"
    -base "" "the URL of the folder, for the links of the summary"
    -ztk  "" "the ztk program"
} {
    if {$run eq ""} {set run [string trim [dev::read [dev::path .dev runs latest]]]}
    if {![file exists [dev::path .dev runs $run events.tsv]]} {dev::fail "no run $run in .dev/runs"}
    if {$out eq ""} {set out [dev::path .dev report]}
    set out [file normalize $out]
    file delete -force $out
    file mkdir $out
    exec [dev::ztk $ztk] --headless --allow exec,env,event,file [dev::path tools dev panel report.tcl] \
        $run $out $base >@stdout 2>@stderr
    puts "report: $out/summary.md"
}
