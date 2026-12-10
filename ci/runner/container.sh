#!/bin/sh
# Prints `container=JSON`, the container of a job on our own runner, for
# $GITHUB_OUTPUT: the image of ci/runner/Dockerfile (its tag is the start
# of the hash of the file), the volume of the Zig cache, and the limits.
# ci.yml and the nightly workflows call it, so they use one image.
#
#   ci/runner/container.sh >> "$GITHUB_OUTPUT"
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
printf 'container={"image":"ghcr.io/beetlebugorg/ztcl-ci:%s","volumes":["%s:/zig-cache"],"options":"%s"}\n' "$tag" "$vol" "$opts"
