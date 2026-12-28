#!/bin/sh
# Prints `container=JSON`, the container of a job on our own runner, for
# $GITHUB_OUTPUT: the image of ci/runner/Dockerfile (its tag is the start
# of the hash of the file), the volume of the Zig cache, and the limits.
# ci.yml and the nightly workflows call it, so they use one image.
#
#   ci/runner/container.sh ?github? >> "$GITHUB_OUTPUT"
#
# With `github`, the container is for a runner of GitHub. Its user
# runner has uid 1001, and the folders of the job belong to it, such as
# the temp folder where an action writes its state: the user ci (uid
# 1000) of the image cannot write there. So the container runs as uid
# 1001, the Zig cache is in /github/home (HOME of a job container, of
# that user), and there is no volume, as each run has a new machine.
#
# The container has no privileges, a limit of CPUs, memory, and
# processes, and a low CPU share, so that it does not starve the other
# work of the host.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(dirname "$0")
tag=$(sha256sum < "$here/Dockerfile" | cut -c1-16)
vol=ztcl-zig-main
opts="--cpus 4 --memory 8g --cpu-shares 256 --pids-limit 4096 --cap-drop ALL --security-opt no-new-privileges"
if [ "${1:-}" = github ]; then
  env='{"ZIG_GLOBAL_CACHE_DIR":"/github/home/zig-cache/global","ZIG_LOCAL_CACHE_DIR":"/github/home/zig-cache/local"}'
  printf 'container={"image":"ghcr.io/beetlebugorg/ztcl-ci:%s","env":%s,"options":"%s --user 1001:1001"}\n' "$tag" "$env" "$opts"
else
  printf 'container={"image":"ghcr.io/beetlebugorg/ztcl-ci:%s","volumes":["%s:/zig-cache"],"options":"%s"}\n' "$tag" "$vol" "$opts"
fi
