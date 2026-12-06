#!/bin/sh
# The spec tests of WebAssembly 2.0 on the engine of ztcl, with the JIT
# and with -nojit: fetches test/core of WebAssembly/spec at the commit
# SPEC_COMMIT (the tag wg-2.0) into DIR, turns each .wast into JSON with
# wasm-tools, and runs `zig build wasm-spec` on the result.
#
#   tests/wasm-spec.sh [DIR]
#
# CI (the job wasm-engine) and the gate (./dev check run) run it. It needs
# git, network access to github.com, and wasm-tools on the PATH.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
dir=${1:-spec}
: "${SPEC_COMMIT:=fffc6e12fa454e475455a7b58d3b5dc343980c10}"
root=$(pwd)
rm -rf "$dir"
git init -q "$dir"
cd "$dir"
git remote add origin https://github.com/WebAssembly/spec.git
git fetch -q --depth 1 origin "$SPEC_COMMIT"
git checkout -q FETCH_HEAD -- test/core
for f in test/core/*.wast; do
    n=$(basename "$f" .wast)
    mkdir -p "json/$n"
    wasm-tools json-from-wast "$f" -o "json/$n/$n.json" --wasm-dir "json/$n" > /dev/null
done
json=$(pwd)/json
cd "$root"
zig build wasm-spec -- "$json"/*/*.json
zig build wasm-spec -- -nojit "$json"/*/*.json
