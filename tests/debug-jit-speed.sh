#!/bin/sh
# A Debug program with the JIT is about as fast as with no JIT. Its
# allocators record a stack trace for each allocation, and a trace through
# JIT code at an address of no module made std.debug load the unwind tables
# again each time (issue 1117: 13 times slower). The JIT slots in the .bss
# of a Debug build on Linux (src/jit/mem.zig) keep such a trace fast.
#
# The check compares the time of one script with the JIT and with
# --no-jit, so it needs no limit in seconds of the machine.
#
#   tests/debug-jit-speed.sh ?RUNNER?
#
# RUNNER is a Debug build of ztcl (default zig-out/bin/ztcl).
# SPDX-License-Identifier: BSD-2-Clause
set -eu
tcl=${1:-zig-out/bin/ztcl}
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
# A proc that the JIT compiles, with an allocation in each turn of its loop.
cat > "$dir/alloc.tcl" <<'EOF'
proc f {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} {
        lappend l [string repeat x [expr {$i % 40}]]
    }
    llength $l
}
for {set k 0} {$k < 20} {incr k} { f 5000 }
EOF
ms() {
    s=$(date +%s%N)
    "$@" > /dev/null
    e=$(date +%s%N)
    echo $(( (e - s) / 1000000 ))
}
jit=$(ms "$tcl" "$dir/alloc.tcl")
nojit=$(ms "$tcl" --no-jit "$dir/alloc.tcl")
echo "debug-jit-speed: ${jit} ms with the JIT, ${nojit} ms with no JIT"
if [ "$jit" -gt $((nojit * 3)) ]; then
    echo "debug-jit-speed: the run with the JIT lasts more than 3 times the run with no JIT" >&2
    exit 1
fi
