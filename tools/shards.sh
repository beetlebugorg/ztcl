#!/bin/sh
# Runs N parts of one command at the same time, and prints the output of
# each part in the order of the parts.
#
#   tools/shards.sh N DIR COMMAND ARG ...
#
# Each word {i} in an argument becomes the number of the part, from 0 to
# N - 1. Part K writes its output to DIR/part-K.log. The script exits
# with 1 when a part fails. With N = 1, the command runs once, with
# {i} as 0, and its output goes straight to the output of the script.
#
# Example: the examples of the docs in 4 parts.
#
#   tools/shards.sh 4 /tmp/docex zig-out/bin/ztcl --allow file,channels,exec \
#       --tclsh tools/doc-examples.tcl zig-out/bin/ztcl --shard {i}/4 --reference
# SPDX-License-Identifier: BSD-2-Clause
set -u
[ $# -ge 3 ] || { echo "usage: tools/shards.sh N DIR COMMAND ARG ..." >&2; exit 2; }
n=$1 dir=$2
shift 2
case $n in ''|*[!0-9]*|0) echo "tools/shards.sh: N must be a number of 1 or more" >&2; exit 2 ;; esac
# part K COMMAND...: runs the command with each {i} replaced by K.
part() {
    k=$1
    shift
    for a in "$@"; do
        shift
        set -- "$@" "$(printf '%s' "$a" | sed "s/{i}/$k/g")"
    done
    "$@"
}
if [ "$n" -eq 1 ]; then
    part 0 "$@"
    exit $?
fi
mkdir -p "$dir"
k=0
pids=
while [ "$k" -lt "$n" ]; do
    part "$k" "$@" > "$dir/part-$k.log" 2>&1 &
    pids="$pids $!"
    k=$((k + 1))
done
status=0
for p in $pids; do wait "$p" || status=1; done
k=0
while [ "$k" -lt "$n" ]; do
    cat "$dir/part-$k.log"
    k=$((k + 1))
done
exit $status
