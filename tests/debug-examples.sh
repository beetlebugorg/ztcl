#!/bin/sh
# Runs the examples of the debugging pages (examples/debug/) and checks
# the lines that the pages show: the report of ztcl debug --explain, the
# limit errors with --report, the probe records at a limit, the compute
# units of the slow proc and its fix, and the answers of an MCP session.
#
#   tests/debug-examples.sh [ztcl]
#
# The default program is zig-out/bin/ztcl. The examples run in the
# folder of the repository, as the pages show.
# SPDX-License-Identifier: BSD-2-Clause
set -u
top=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ztcl=$(CDPATH= cd -- "$(dirname -- "${1:-$top/zig-out/bin/ztcl}")" && pwd)/$(basename -- "${1:-ztcl}")
cd "$top" || exit 1
fail=0
# has NAME OUTPUT LINE: OUTPUT has a line that equals LINE.
has() {
    if printf '%s\n' "$2" | grep -qxF -- "$3"; then
        echo "ok: $1"
    else
        echo "FAIL: $1: no line \"$3\" in:"
        printf '%s\n' "$2" | head -20
        fail=1
    fi
}
# hasre NAME OUTPUT REGEX: OUTPUT has a line that the extended regular
# expression REGEX matches whole. The memory counts differ between
# builds and changes, so a report line matches them as digits.
hasre() {
    if printf '%s\n' "$2" | grep -qxE -- "$3"; then
        echo "ok: $1"
    else
        echo "FAIL: $1: no line that matches \"$3\" in:"
        printf '%s\n' "$2" | head -20
        fail=1
    fi
}

# ---- average.tcl: docs/debug/probes.md ----
out=$("$ztcl" debug --explain examples/debug/average.tcl 2>&1)
has "explain: the error" "$out" "error: divide by zero"
has "explain: the change of n" "$out" "  n: 1 -> 0 (line 6 to 8)"

# ---- over-limit.tcl: docs/debug/limits.md ----
out=$("$ztcl" --compute 1000000 --report examples/debug/over-limit.tcl 2>&1)
has "limit: the error" "$out" "examples/debug/over-limit.tcl:18: compute limit reached"
hasre "limit: the report" "$out" "report compute=1000000 mem=[0-9]+ peak=[0-9]+"
out=$("$ztcl" debug --compute 1000000 --last 3 -p "-proc countWords -line 6 -capture {i line}" examples/debug/over-limit.tcl 2>&1)
has "limit: the probe" "$out" "  p2 line countWords line 6: 166665 hits, 166665 records, 0 dropped, 0 errors"
has "limit: the last record" "$out" "  #166664 p2 proc=countWords line=6 i=1 line="
out=$("$ztcl" --compute 1000000 --report examples/debug/over-limit-fixed.tcl 2>&1)
has "limit fixed: the words" "$out" "words: 5"
hasre "limit fixed: the report" "$out" "report compute=15 mem=[0-9]+ peak=[0-9]+"
out=$("$ztcl" --mem 10000000 --report examples/debug/over-memory.tcl 2>&1)
has "memory: the error" "$out" "examples/debug/over-memory.tcl:14: the script used too much memory"
hasre "memory: the report" "$out" "report compute=[0-9]+ mem=[0-9]+ peak=[0-9]+"
out=$("$ztcl" debug --mem 10000000 --last 2 -p "-proc lookup -capture {{[array size ::cache]}}" examples/debug/over-memory.tcl 2>&1)
# The memory limit sets the count. Each hit is a record or a drop: a
# hit whose capture runs out of memory counts in dropped. The last
# record has the item and the size of the cache of the same call.
hits=$(printf '%s\n' "$out" | sed -n 's/^  p2 proc lookup: \([0-9][0-9]*\) hits, \([0-9][0-9]*\) records, \([0-9][0-9]*\) dropped,.*/\1 \2 \3/p')
if [ -n "$hits" ]; then
    set -- $hits
    n=$(printf '%s\n' "$out" | sed -n 's/^  #[0-9][0-9]* p2 proc=lookup words=lookup item-\([0-9][0-9]*\) .*/\1/p' | tail -1)
    if [ "$1" = "$(($2 + $3))" ]; then echo "ok: memory: the hits are the records and the drops"; else echo "FAIL: memory: $1 hits, $2 records, $3 dropped"; fail=1; fi
    has "memory: the last record" "$out" "  #$(($2 - 1)) p2 proc=lookup words=lookup item-$n [array size ::cache]=$n"
else
    has "memory: the hits of the probe" "$out" "  p2 proc lookup: N hits, N records, 0 dropped, 0 errors"
fi

# ---- slow-proc.tcl: docs/debug/slow.md ----
for f in slow-proc slow-proc-fixed; do
    out=$("$ztcl" --report examples/debug/$f.tcl 2>&1)
    has "$f: the sum" "$out" "299995"
    # The memory differs between the two, and the compute units are equal.
    if printf '%s\n' "$out" | grep -q '^report compute=700009 '; then echo "ok: $f: the compute units"; else echo "FAIL: $f: the compute units"; fail=1; fi
done

# ---- mcp-session.jsonl: docs/debug/mcp.md ----
out=$(cd examples/debug && "$ztcl" debug --mcp <mcp-session.jsonl 2>&1)
answer() { printf '%s\n' "$out" | grep "\"id\":$1,"; }
check_answer() { # NAME ID TEXT: the answer ID has TEXT.
    if answer "$2" | grep -qF -- "$3"; then echo "ok: $1"; else echo "FAIL: $1: $(answer "$2" | cut -c1-300)"; fail=1; fi
}
check_answer "mcp: run gives the error" 2 'error: divide by zero\ncode: ARITH DIVZERO' 
check_answer "mcp: run gives the locals" 2 'average {3 -3}\n    items = 3 -3\n    total = 0\n    n = 0\n    x = -3'
check_answer "mcp: the probe records" 3 '#4 p2 proc=average line=6 x=-3 n=1'
check_answer "mcp: the records with where" 4 '{\"seq\":4,\"units\":33,\"thread\":0,\"probe\":\"p2\",\"kind\":\"line\",\"proc\":\"average\",\"line\":6,\"values\":{\"x\":\"-3\",\"n\":\"1\"}}'
check_answer "mcp: eval in the last run" 5 '"text":"10"'
exit $fail
