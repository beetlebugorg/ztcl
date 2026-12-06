#!/bin/sh
# Builds a program with `ztcl build` from a script, a sourced file, and a
# folder of data, runs it, and builds it for each target from this host:
# the gate form of the steps "Build and run a binary" and "Build each
# target from Linux" of the job build-native of CI. The program for
# aarch64 Linux runs under qemu-aarch64 when the host has it.
#
#   tests/build-native.sh [DIR]
#
# It needs zig-out/bin/ztcl and its runtimes (zig build install runtimes).
# SPDX-License-Identifier: BSD-2-Clause
set -eu
root=$(pwd)
z=$root/zig-out/bin/ztcl
dir=${1:-app}
rm -rf "$dir"
mkdir -p "$dir/data"
printf 'puts "hello from [file tail [info script]] $argv"\nsource [file join [file dirname [info script]] lib.tcl]\n' > "$dir/main.tcl"
printf 'set f [open //zipfs:/app/data/msg.txt]\nputs [gets $f]\nclose $f\n' > "$dir/lib.tcl"
echo "a file in the payload" > "$dir/data/msg.txt"
cd "$dir"
"$z" build -o hello --embed lib.tcl --embed data main.tcl
test "$(./hello a b)" = "$(printf 'hello from main.tcl a b\na file in the payload')"
for t in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows aarch64-windows; do
    "$z" build --target $t -o hello-$t --embed lib.tcl --embed data main.tcl
done
"$root/zig-out/bin/ztcl" --allow file,channels --tclsh "$root/tools/pe-imports.tcl" hello-x86_64-windows hello-aarch64-windows
if command -v qemu-aarch64 > /dev/null; then
    test "$(qemu-aarch64 ./hello-aarch64-linux x | head -1)" = "hello from main.tcl x"
fi
echo "build-native: ok"
