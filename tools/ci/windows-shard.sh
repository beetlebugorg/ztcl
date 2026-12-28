#!/bin/sh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs one shard of the unit tests of zig-out/bin/ztcl-unit (zig build
# test-bin) as a step of its own on a Windows runner, with a line of the
# memory of the runner each 10 seconds and one after the shard
# (tools/ci/memory.ps1). A runner that stops answering keeps no log, but
# the steps API keeps the state of each step, so the step of the shard
# says where it stopped. A cancelled job keeps no log of its steps at
# all, so the output of the shard also goes to
# $RUNNER_TEMP/unit-parts/part-K.txt, for an upload as an artifact.
#
#   sh tools/ci/windows-shard.sh K/N
set -u
shard=$1
dir=${RUNNER_TEMP:-.}/unit-parts
mkdir -p "$dir"
out=$dir/part-$((${shard%/*} + 1)).txt
powershell -NoProfile -ExecutionPolicy Bypass -File tools/ci/memory.ps1 -Every 10 -Summary "${GITHUB_STEP_SUMMARY:-}" &
watch=$!
{
    zig-out/bin/ztcl-unit --shard="$shard" --cache-dir=.zig-cache
    echo $? > "$out.rc"
} 2>&1 | tee "$out"
rc=$(cat "$out.rc")
rm -f "$out.rc"
kill "$watch" 2> /dev/null
powershell -NoProfile -ExecutionPolicy Bypass -File tools/ci/memory.ps1
exit "$rc"
