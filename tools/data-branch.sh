#!/bin/sh
# Adds one file of a night to the branch bench-data of origin, as
# DIR/YYYY-MM-DD.tsv, for the nightly workflows.
#
#   tools/data-branch.sh DIR FILE "SUBJECT"
#
# The branch has only the files of the nights; the script makes it when
# it is not there. Two jobs write to it, so a push that loses the race
# takes the new head and tries again, three times at most.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
dir=$1
file=$2
subject=$3
day=$(date -u +%F)
for try in 1 2 3; do
    git worktree remove --force data 2>/dev/null || rm -rf data
    git worktree prune
    if git fetch -q origin bench-data; then
        git worktree add -q data FETCH_HEAD
    else
        git worktree add -q --detach data
        git -C data checkout -q --orphan bench-data
        git -C data rm -rq --cached . && git -C data clean -fdxq
    fi
    mkdir -p "data/$dir"
    cp "$file" "data/$dir/$day.tsv"
    git -C data add "$dir"
    git -C data -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
        commit -qm "$subject of $day"
    if git -C data push -q origin HEAD:bench-data; then exit 0; fi
    sleep 10
done
exit 1
