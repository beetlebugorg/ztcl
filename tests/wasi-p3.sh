#!/bin/sh
# The WASI 0.3 component of the spike, with each lift (sync and
# callback): it validates, imports wasi:cli/stdout@0.3.2, and prints its
# line in wasmtime.
#
#   tests/wasi-p3.sh [PREFIX]
#
# CI (the job wasi) and the gate (./dev check run) run it. It needs
# wasm-tools and wasmtime on the PATH.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
prefix=${1:-zig-out}
for lift in sync callback; do
    zig build wasi-spike -Dwasi-lift=$lift --prefix "$prefix/$lift"
    c=$prefix/$lift/bin/wasi-spike.component.wasm
    wasm-tools validate --features component-model,cm-async "$c"
    wit=$(wasm-tools component wit "$c")
    case $wit in *"import wasi:cli/stdout@0.3.2"*) ;; *) echo "no stdout import"; exit 1;; esac
    out=$(timeout 10 wasmtime run "$c")
    case $out in "ztcl: a WASI 0.3.2 stream"*) ;; *) echo "wrong output: $out"; exit 1;; esac
done
