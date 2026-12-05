#!/bin/sh
# Runs programs of kostya/benchmarks on ztcl and on a tclsh.
#
#   tools/kostya.sh [--only bf|bf_oo|base64] [--mem BYTES] [--no-jit] [--no-jit-tier2] [-r ztcl] [-t [NAME=]tclsh ...]
#
# Programs: `bf.tcl bench.b`, `bf_oo.tcl bench.b`, and `base64/test.tcl`.
# For each one and each runner, the tool prints the output, the user
# instruction count (`perf stat -e instructions:u`), and the peak resident
# memory. Then, for each tclsh, it prints the ratio of the counts (ztcl
# over the tclsh) and whether the outputs are equal. The `base64` output
# has two time fields. The tool removes them before it compares.
#
# Each -t adds a tclsh, such as -t 8.6=PATH -t 9.1=PATH. Its label is
# tclsh-NAME, or tclsh with no NAME. With no -t, it uses tclsh on the
# PATH.
#
# ztcl runs with the JIT on. `--no-jit` turns it off, and
# `--no-jit-tier2` turns tier 2 off.
#
# The files come from tools/fetch-kostya.sh. Each run happens in a
# temporary folder that holds a copy of the files and a wrapper script.
# The wrapper sets `::env(QUIET)`, so `bf.tcl` prints its checksum. It
# sets the variable the same way for each runner and changes no file. In
# Tcl 9 it also lets the `package require Tcl 8.6` of each program pass.
# ztcl runs with the capability list of the programs, the root folder of
# the temporary folder, and the default network policy `loopback`. The
# programs call `socket` inside `catch`, and no server listens.
#
# Run the tool under the memory cap of AGENTS.md.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ztcl="$here/../zig-out/bin/ztcl"
tclshs=
only="bf bf_oo base64"
mem=
jit=
while [ $# -gt 0 ]; do
    case $1 in
    --only) only=$2; shift 2 ;;
    --mem) mem=$2; shift 2 ;;
    --no-jit) jit=--no-jit; shift ;;
    --no-jit-tier2) jit=--no-jit-tier2; shift ;;
    -r) ztcl=$2; shift 2 ;;
    -t) tclshs="$tclshs $2"; shift 2 ;;
    *) echo "usage: kostya.sh [--only name] [--mem bytes] [--no-jit] [--no-jit-tier2] [-r ztcl] [-t [NAME=]tclsh ...]" >&2; exit 2 ;;
    esac
done
src=$("$here/fetch-kostya.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$src/brainfuck/bf.tcl" "$src/brainfuck/bf_oo.tcl" "$src/brainfuck/bench.b" "$src/base64/test.tcl" "$work/"
cat > "$work/wrap.tcl" <<'W'
set ::env(QUIET) 1
# Each program starts with `package require Tcl 8.6`, which Tcl 9 refuses.
# In Tcl 9 the wrapper asks for 8.6- in its place.
if {[package vsatisfies [info patchlevel] 9-]} {
    rename package ::tcl_package
    proc package {args} {
        if {$args eq {require Tcl 8.6}} {set args {require Tcl 8.6-}}
        tailcall ::tcl_package {*}$args
    }
}
set argv [lassign $argv prog]
source $prog
W
[ -n "$mem" ] || mem=2147483648
[ -n "$tclshs" ] || tclshs=tclsh
# label WORD: the label of a -t word, tclsh-NAME or tclsh.
label() {
    case $1 in
    *=*) echo "tclsh-${1%%=*}" ;;
    *) echo tclsh ;;
    esac
}

# run NAME RUNNER-LABEL COMMAND...: writes out.NAME.LABEL and stats.NAME.LABEL
run() {
    name=$1; label=$2; shift 2
    python3 -I - "$work/out.$name.$label" "$work/err.$name.$label" "$work" "$@" > "$work/stat.$name.$label" <<'P'
import os, subprocess, sys, resource
out, err, cwd = sys.argv[1:4]
cmd = ["perf", "stat", "-x,", "-e", "instructions:u", "-o", out + ".perf", "--"] + sys.argv[4:]
with open(out, "wb") as o, open(err, "wb") as e:
    rc = subprocess.run(cmd, stdout=o, stderr=e, cwd=cwd).returncode
n = 0
try:
    for line in open(out + ".perf"):
        f = line.split(",")
        if len(f) > 2 and "instructions" in f[2]:
            n = int(f[0])
except (OSError, ValueError):
    pass
print(rc, n, resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss * 1024)
P
}

status=0
for name in $only; do
    case $name in
    bf) args="bf.tcl bench.b" ;;
    bf_oo) args="bf_oo.tcl bench.b" ;;
    base64) args="test.tcl" ;;
    *) echo "unknown program $name" >&2; exit 2 ;;
    esac
    echo "== $name"
    run "$name" ztcl "$ztcl" $jit --tcl 8.6 --compute 100000000000 --mem "$mem" \
        --allow package,interp,clock,channels,file,event,socket,exec \
        --root "$work" --tclsh wrap.tcl $args
    labels=ztcl
    for t in $tclshs; do
        l=$(label "$t")
        run "$name" "$l" "${t#*=}" wrap.tcl $args
        labels="$labels $l"
    done
    for l in $labels; do
        set -- $(cat "$work/stat.$name.$l")
        echo "-- $l: exit=$1 instructions=$2 peak_rss_bytes=$3"
        sed 's/, [0-9.e-]*$//' "$work/out.$name.$l"
        if [ -s "$work/err.$name.$l" ]; then echo "(stderr)"; head -c 400 "$work/err.$name.$l"; fi
        echo "$1 $2" > "$work/rc.$name.$l"
    done
    read -r rc_ztcl ins_ztcl < "$work/rc.$name.ztcl"
    # Compare with the time fields removed.
    sed 's/, [0-9.e-]*$//' "$work/out.$name.ztcl" > "$work/n.z"
    for l in $labels; do
        [ "$l" = ztcl ] && continue
        read -r rc_t ins_t < "$work/rc.$name.$l"
        sed 's/, [0-9.e-]*$//' "$work/out.$name.$l" > "$work/n.t"
        if cmp -s "$work/n.z" "$work/n.t" && [ "$rc_ztcl" = 0 ]; then same=equal; else same=DIFFER; status=1; fi
        ratio=$(python3 -I -c "import sys; a,b=int(sys.argv[1]),int(sys.argv[2]); print('%.2f' % (a/b) if b else 'n/a')" "$ins_ztcl" "$ins_t")
        echo "-- ratio ztcl/$l instructions: $ratio  outputs: $same"
    done
done
exit $status
