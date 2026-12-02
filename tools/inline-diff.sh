#!/bin/sh
# Compares each script of tests/jit/ and tests/mem/ with the inline forms
# of the bytecode on and off (ztcl#1241).
#
#   tools/inline-diff.sh [runner]
#
# The runner runs each script twice: as it is, and with --no-inline, where
# each command runs in its plain form. The two outputs (stdout and stderr)
# must be equal. The compute units and the memory count of the two runs
# differ by design, so a script that prints them shows a difference that
# is not a fault: the list `skip` below names those scripts. Each script
# also runs with the JIT at threshold 0 against the plain form. Prints one
# line for each difference and a total, and exits 1 when a script differs.
# SPDX-License-Identifier: BSD-2-Clause
here=$(cd "$(dirname "$0")" && pwd)
root="$here/.."
tcl=${1:-$root/zig-out/bin/ztcl}
skip=" "
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
n=0; bad=0
for f in "$root"/tests/jit/*.tcl "$root"/tests/mem/*.tcl; do
    [ -f "$f" ] || continue
    name=$(basename "$f")
    case "$skip" in *" $name "*) continue ;; esac
    n=$((n + 1))
    dir=$(dirname "$f")
    (cd "$dir" && "$tcl" "$f" > "$work/a" 2>&1)
    (cd "$dir" && "$tcl" --no-inline "$f" > "$work/b" 2>&1)
    (cd "$dir" && "$tcl" --jit-threshold 0 "$f" > "$work/c" 2>&1)
    if ! cmp -s "$work/a" "$work/b"; then
        bad=$((bad + 1)); echo "differs: $name (inline on and off)"
        diff "$work/a" "$work/b" | head -6
    elif ! cmp -s "$work/c" "$work/b"; then
        bad=$((bad + 1)); echo "differs: $name (JIT at threshold 0 and inline off)"
        diff "$work/c" "$work/b" | head -6
    fi
done
echo "total: $n scripts, $bad differ"
[ "$bad" -eq 0 ]
