#!/bin/sh
# Runs all files of the Tcl 8.6.16 suite with the suite runner, without
# and with the JIT, and writes docs/dev/suite.md, docs/dev/suite-tests.tsv,
# and docs/dev/suite-counts.tsv with tools/suite-md.py. Then
# tools/compat-md.py writes docs/compatibility.md and docs/site/compat.json,
# and tools/compat-chart.py writes the chart of docs/site/index.html.
#
#   zig build -Doptimize=ReleaseSafe suite-runner
#   tools/suite-run.sh [-d dir] [-O optimize]
#
#   -d  The folder for the logs. The default is a new temporary folder.
#   -O  The optimize mode of the build, for the page. The default is
#       ReleaseSafe.
#
# The two runs go one after the other. The http tests of the two runs
# use the same local port, so a run at the same time fails some of them.
# SPDX-License-Identifier: BSD-2-Clause
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
dir=; opt=ReleaseSafe
while getopts d:O: o; do
    case $o in
    d) dir=$OPTARG ;;
    O) opt=$OPTARG ;;
    *) exit 2 ;;
    esac
done
[ -n "$dir" ] || dir=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-suite-run.XXXXXX") || exit 1
mkdir -p "$dir" || exit 1
run="$here/../zig-out/bin/ztcl-suite"
"$here/../dev" suite run -all -runner "$run" -out "$dir/files.tsv" -records "$dir/tests.tsv" > "$dir/out.txt" 2>&1
"$here/../dev" suite run -all -jit -runner "$run" -out "$dir/files-jit.tsv" -records "$dir/tests-jit.tsv" > "$dir/out-jit.txt" 2>&1
tail -1 "$dir/out.txt"
tail -1 "$dir/out-jit.txt"
{
    printf 'date\t%s\n' "$(date -u +%Y-%m-%d)"
    printf 'commit\t%s\n' "$(git -C "$here/.." rev-parse --short HEAD)"
    printf 'optimize\t%s\n' "$opt"
} > "$dir/meta"
python3 -I "$here/suite-md.py" "$dir"
python3 -I "$here/compat-md.py"
python3 -I "$here/compat-chart.py" "$here/../docs/site/compat.json" "$here/../docs/site/index.html"
echo "logs: $dir"
