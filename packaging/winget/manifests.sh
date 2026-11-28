#!/bin/sh
# Writes the three winget manifests of a version into a folder with the
# layout of microsoft/winget-pkgs:
#
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.yaml
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.installer.yaml
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.locale.en-US.yaml
#
#   packaging/winget/manifests.sh <version> <dist folder> <out folder>
#
# The version is the tag with no v (0.1.0-alpha). The dist folder has
# the archives of the release. winget wants the hash in capital letters.
# SPDX-License-Identifier: BSD-2-Clause
set -eu

version=${1:?usage: manifests.sh <version> <dist> <out>}
dist=${2:?usage: manifests.sh <version> <dist> <out>}
out=${3:?usage: manifests.sh <version> <dist> <out>}
repo=${GITHUB_REPOSITORY:-beetlebugorg/ztcl}
here=$(dirname "$0")
releases="https://github.com/$repo/releases/download/v$version"

sha=$(sha256sum "$dist/ztcl-$version-x86_64-windows.zip" | cut -d' ' -f1 | tr 'a-f' 'A-F')
dir="$out/manifests/b/beetlebugorg/ztcl/$version"

mkdir -p "$dir"
render() {
    sed -e "s|@VERSION@|$version|g" \
        -e "s|@RELEASES@|$releases|g" \
        -e "s|@SHA_X86_64_WINDOWS@|$sha|" \
        "$here/$1" > "$dir/$2"
}
render version.yaml.in beetlebugorg.ztcl.yaml
render installer.yaml.in beetlebugorg.ztcl.installer.yaml
render locale.en-US.yaml.in beetlebugorg.ztcl.locale.en-US.yaml
echo "$dir"
