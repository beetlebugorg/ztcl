#!/bin/sh
# Runs the scripts of bench/size/, each of which grows one value to many
# megabytes by small steps, and fails when one runs longer than its
# limit. A cost that grows with the square of the size makes a script
# 100 or 1,000 times slower, so the limit is far above a normal run:
# noise on a busy machine does not fail the gate, and a cliff does.
#
#   tools/size-gate.sh [-r runner] [-l seconds]
#
# The default runner is zig-out/bin/ztcl, which must be a ReleaseFast or
# ReleaseSafe build. The default limit is 10 seconds for each script;
# each one takes well under a second on a laptop.
# Run the tool under the memory cap of AGENTS.md.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
runner=zig-out/bin/ztcl
limit=10
while [ $# -gt 0 ]; do
    case $1 in
        -r) runner=$2; shift 2 ;;
        -l) limit=$2; shift 2 ;;
        *) echo "usage: tools/size-gate.sh [-r runner] [-l seconds]" >&2; exit 2 ;;
    esac
done
fail=0
for f in bench/size/*.tcl; do
    t0=$(date +%s%N)
    if ! out=$(timeout "$((limit + 5))" "$runner" "$f"); then
        echo "FAIL $f: no result in $((limit + 5)) s"
        fail=1
        continue
    fi
    t1=$(date +%s%N)
    ms=$(( (t1 - t0) / 1000000 ))
    if [ "$ms" -gt "$((limit * 1000))" ]; then
        echo "FAIL $f: $ms ms, limit $((limit * 1000)) ms"
        fail=1
    else
        echo "ok   $f: $ms ms ($out)"
    fi
done
exit $fail
