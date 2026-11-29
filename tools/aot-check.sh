#!/bin/sh
# Checks the AOT target of the code generators of tier 1
# (src/jit/aot.zig, docs/dev/aot-tasks/ task 05) on each script of
# tests/jit/:
#
# 1. With --jit-aot-check, the runner makes the code of each function of
#    tier 1 again with the AOT target, which needs no executable memory,
#    and compares the bytes with the bytes of the JIT. It runs with tier 2
#    on and off, because tier 2 adds counters to the code of tier 1.
# 2. Two runs of the script, each in its own process with its own
#    addresses, write the code of each function with --jit-dump, tier 1
#    and tier 2, and the two folders must have the same bytes. Code with
#    an address of the process in it would differ.
#
# Usage: tools/aot-check.sh [runner] [script ...]
# SPDX-License-Identifier: BSD-2-Clause
set -u
here=$(cd "$(dirname "$0")" && pwd)
runner=${1:-$here/../zig-out/bin/ztcl}
[ $# -gt 0 ] && shift
cd "$here/.." || exit 1
[ $# -gt 0 ] || set -- tests/jit/*.tcl
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-aot.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
bad=0 files=0 fns=0 bytes=0 ins=0
for f in "$@"; do
    # The flags of tools/jit-diff.sh: Tcl 8.6 unless the script names a
    # release.
    flags=$(sed -n 's/^# jit-diff-flags: //p' "$f" | head -1)
    case $flags in *--tcl*) ;; *) flags="--tcl 8.6 $flags" ;; esac
    files=$((files + 1))
    for t2 in "--jit-tier2-count 2" "--no-jit-tier2"; do
        # shellcheck disable=SC2086
        "$runner" $flags --compute 1000000000 --jit-threshold 0 $t2 --jit-aot-check "$f" >/dev/null 2>"$tmp/err"
        if grep -q '^aot-check: function' "$tmp/err"; then
            echo "$f ($t2):"
            grep '^aot-check: function' "$tmp/err"
            bad=$((bad + 1))
        fi
        n=$(sed -n 's/^aot-check: \([0-9]*\) functions.*/\1/p' "$tmp/err" | tail -1)
        fns=$((fns + ${n:-0}))
        # The size of the code of tier 1 alone, from the run with no tier 2.
        if [ "$t2" = "--no-jit-tier2" ]; then
            b=$(sed -n 's/^aot-check: .* \([0-9]*\) bytes, \([0-9]*\) instructions$/\1/p' "$tmp/err" | tail -1)
            i=$(sed -n 's/^aot-check: .* \([0-9]*\) bytes, \([0-9]*\) instructions$/\2/p' "$tmp/err" | tail -1)
            bytes=$((bytes + ${b:-0}))
            ins=$((ins + ${i:-0}))
        fi
    done
    rm -rf "$tmp/a" "$tmp/b"
    mkdir "$tmp/a" "$tmp/b"
    for d in a b; do
        # shellcheck disable=SC2086
        "$runner" $flags --compute 1000000000 --jit-threshold 0 --jit-tier2-count 2 --jit-dump "$tmp/$d" "$f" >/dev/null 2>&1
    done
    if ! diff -r "$tmp/a" "$tmp/b" >/dev/null; then
        echo "$f: two runs gave other code:"
        diff -rq "$tmp/a" "$tmp/b" | head -5
        bad=$((bad + 1))
    fi
done
echo "aot-check.sh: $files scripts, $fns functions checked, $bad failures"
[ "$ins" -gt 0 ] && echo "aot-check.sh: tier 1 without tier 2: $bytes bytes of code for $ins instructions, $((bytes / ins)) bytes each"
[ "$bad" -eq 0 ]
