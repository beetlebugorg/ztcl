#!/bin/sh
# The Rust examples of the device commands (examples/wasm/device-rust):
# each one builds for wasm32-unknown-unknown and runs in zig-out/bin/ztcl
# with fake devices, and its output must be its expected.txt.
#
#   tests/device-examples.sh [OUT]
#
# CI (the job device-examples) and the gate (./dev check run) run it. It
# needs cargo with the target wasm32-unknown-unknown, and a built runner.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
out=${1:-.}
mkdir -p "$out"
for n in battery position motion sound; do
    d=examples/wasm/device-rust/$n
    case $n in
        battery) c=device ;;
        position) c=location ;;
        motion) c=sensors ;;
        sound) c=audio ;;
    esac
    cargo build --release --target wasm32-unknown-unknown --manifest-path "$d/Cargo.toml"
    zig-out/bin/ztcl --allow "package,file,channels,event,$c" --fake-device "$d/host.tcl" > "$out/out-$n.txt"
    diff "$d/expected.txt" "$out/out-$n.txt"
done
