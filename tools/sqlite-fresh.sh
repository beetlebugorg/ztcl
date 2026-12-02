#!/bin/sh
# Builds and runs the smoke test of the module sqlite as a machine with
# no copy of the SQLite package does (ztcl#1247): with a new global
# cache of Zig and a new folder of packages (zig-pkg-fresh, in the
# project: a package such as ghostty needs its folder under the build
# root). Zig fetches the zip of build.zig.zon and checks its hash.
#
#   tools/sqlite-fresh.sh
#
# ZIG names the compiler (zig by default). The new cache compiles each
# step again, so the run is slow (about 3 minutes).
#
# `zig fetch URL` (Zig 0.17.0) keeps the top folder of the zip in the
# archive that it puts in the cache, under the hash of the package with
# no top folder. A build that unpacks that archive gets another hash, so
# a cache that `zig fetch` filled is no proof of the hash.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
zig=${ZIG:-zig}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp" zig-pkg-fresh' EXIT
ZIG_GLOBAL_CACHE_DIR="$tmp" ZIG_LOCAL_PKG_DIR=zig-pkg-fresh $zig build sqlite-smoke -Dmod-sqlite=true --summary line
hash=$(sed -n '/\.sqlite = /,/}/s/.*\.hash = "\(.*\)".*/\1/p' build.zig.zon)
[ -f "zig-pkg-fresh/$hash/sqlite3.c" ] || { echo "FAIL: no sqlite3.c at the root of the package $hash"; exit 1; }
echo "ok: the package $hash"
