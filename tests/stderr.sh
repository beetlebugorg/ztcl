#!/bin/sh
# Checks that puts stderr of the runner goes to file descriptor 2 and puts
# stdout to file descriptor 1 (ztcl#1224), in the runner and as tclsh,
# and that the two keep their order on one stream. The same holds with
# each single capability of --allow (ztk#868: with thread, puts stderr
# went to file descriptor 1), from the list of src/caps.zig.
#
#   tests/stderr.sh [runner]
#
# The runner is zig-out/bin/ztcl by default.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
runner=${1:-zig-out/bin/ztcl}
case $runner in /*) ;; *) runner=$PWD/$runner ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
caps=$(awk '/pub const Capability = enum/{on=1;next} on&&/^};/{exit} on&&/^    [a-z_]+ = /{sub(/^    /,"");sub(/ =.*/,"");print}' "$root/src/caps.zig")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
printf 'puts stderr E\nputs O\n' > t.tcl
printf 'puts -nonewline stdout a\nputs stderr b\nputs c\n' > order.tcl
bad=0
check() {
    if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAIL $1: got '$2', want '$3'"; bad=1; fi
}
check "stdout of the runner" "$("$runner" t.tcl 2>/dev/null)" "O"
check "stderr of the runner" "$("$runner" t.tcl 2>&1 >/dev/null)" "E"
check "stdout with stderr closed" "$("$runner" t.tcl 2>&-)" "O"
check "stdout of --tclsh" "$("$runner" --tclsh t.tcl 2>/dev/null)" "O"
check "stderr of --tclsh" "$("$runner" --tclsh t.tcl 2>&1 >/dev/null)" "E"
check "the order on one stream" "$("$runner" order.tcl 2>&1)" "ab
c"
[ -n "$caps" ] || { echo "FAIL: no capability in src/caps.zig"; bad=1; }
for cap in $caps; do
    # A capability that this build or host lacks stops the runner before
    # the script: then neither stream has the line, and the check skips it.
    out=$("$runner" --allow "$cap" t.tcl 2>/dev/null) || true
    err=$("$runner" --allow "$cap" t.tcl 2>&1 >/dev/null) || true
    if [ "$out" != "O" ] && [ "$err" != "E" ] && [ "$out" != "E
O" ]; then echo "skip --allow $cap: $(echo "$err" | head -1)"; continue; fi
    check "stdout with --allow $cap" "$out" "O"
    check "stderr with --allow $cap" "$err" "E"
done
exit $bad
