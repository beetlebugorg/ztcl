#!/bin/sh
# Runs the comparison benchmarks and the micro benchmarks of the site in
# one quiet window, then makes the charts and prints the summary.
#
#   bench/compare/quiet-run.sh --ztcl PATH --tcl-deps [NAME=]DIR ... [--tclsh [NAME=]PATH ...] [RUN.PY FLAGS]
#
# It builds no ztcl. Give a ReleaseFast runner with --ztcl. --tcl-deps is
# the folder of tcllib and tcltls for the json and tls tasks of tclsh.
# Each --tclsh adds a tclsh release, such as --tclsh 8.6=PATH --tclsh
# 9.0=PATH --tclsh 9.1=PATH. With none, it uses tclsh on the PATH. A
# tcltls binary loads in one release of Tcl only, so with more than one
# release give each its folder: --tcl-deps 8.6=DIR --tcl-deps 9.0=DIR.
# A path cannot have a single quote, and a DIR must be absolute.
# Other flags go to run.py, such as --taskset 2 --taskset-aux 3,
# --rounds 15, or --force.
#
# The steps:
#   1. run.py --check: small inputs, one round, the outputs must agree.
#      It also builds the Go and Zig programs and makes the inputs.
#   2. run.py: the pre-flight check, a warm-up round, and the rounds.
#   3. chart.py: the SVG charts in docs/site/bench/.
#   4. chart.py --markdown: the table of docs/performance.md and the
#      summary lines, in bench/compare/.work/summary.md.
#   5. tools/bench/bench-site.tcl: the micro benchmark tables, in
#      bench/compare/.work/site-tables.md.
# SPDX-License-Identifier: BSD-2-Clause
set -eu

ztcl=
deps=
tflags=
while [ $# -gt 0 ]; do
    case $1 in
        --ztcl) ztcl=$2; shift 2 ;;
        --tcl-deps) deps="$deps --tcl-deps '$2'"; shift 2 ;;
        --tclsh) tflags="$tflags --tclsh '$2'"; shift 2 ;;
        -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) break ;;
    esac
done
if [ -z "$ztcl" ] || [ -z "$deps" ]; then
    echo "usage: $0 --ztcl PATH --tcl-deps [NAME=]DIR ... [--tclsh [NAME=]PATH ...] [RUN.PY FLAGS]" >&2
    exit 2
fi
[ -n "$tflags" ] || tflags="--tclsh '$(command -v tclsh || echo tclsh)'"
ztcl=$(realpath "$ztcl")
cd "$(dirname "$0")/../.."
work=bench/compare/.work
mkdir -p "$work"

start=$(date +%s)
eval "python3 -I bench/compare/run.py --check --ztcl \"\$ztcl\" $tflags $deps"
eval "python3 -I bench/compare/run.py --ztcl \"\$ztcl\" $tflags $deps \"\$@\""
python3 -I bench/compare/chart.py
python3 -I bench/compare/chart.py --markdown > "$work/summary.md"
eval "\"\$ztcl\" --allow file,channels,exec,clock --tclsh tools/bench/bench-site.tcl --ztcl \"\$ztcl\" $tflags --out \"\$work/site-tables.md\""
end=$(date +%s)

cat "$work/summary.md"
echo
echo "The micro benchmark tables: $work/site-tables.md"
echo "The results: bench/compare/results.tsv. The charts: docs/site/bench/."
echo "Run time: $(( (end - start) / 60 )) minutes."
