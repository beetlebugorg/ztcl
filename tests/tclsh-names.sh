#!/bin/sh
# Checks the names tclsh, tclsh9.1, tclsh8.6, tclsh91, and tclsh86t of the runner: a link
# with each name runs a script at the Tcl level of the name, with the
# capabilities of tclsh, the array env, and the arguments of tclsh.
#
#   tests/tclsh-names.sh [runner]
#
# The runner is zig-out/bin/ztcl by default.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
runner=${1:-zig-out/bin/ztcl}
case $runner in /*) ;; *) runner=$PWD/$runner ;; esac
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
for n in tclsh tclsh9.1 tclsh8.6 tclsh91 tclsh86t; do ln -s "$runner" "$n"; done
cat > t.tcl <<'T'
set f [open out.txt w]; puts $f hello; close $f
puts [list [info tclversion] $argv [string trim [exec cat out.txt]] [info exists env(PATH)] [file tail [info nameofexecutable]]]
T
bad=0
check() {
    if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAIL $1: got '$2', want '$3'"; bad=1; fi
}
check "tclsh runs 9.1" "$(./tclsh t.tcl a 'b c')" "9.1 {a {b c}} hello 1 tclsh"
check "tclsh9.1 runs 9.1" "$(./tclsh9.1 t.tcl)" "9.1 {} hello 1 tclsh9.1"
check "tclsh8.6 runs 8.6" "$(./tclsh8.6 t.tcl x)" "8.6 x hello 1 tclsh8.6"
check "tclsh91 runs 9.1" "$(./tclsh91 t.tcl)" "9.1 {} hello 1 tclsh91"
check "tclsh86t runs 8.6" "$(./tclsh86t t.tcl)" "8.6 {} hello 1 tclsh86t"
cat > env.tcl <<'T'
set env(ZTCL_T_NEW) new
set env(HOME) /changed
unset env(ZTCL_T_GONE)
puts [exec sh -c {echo "${ZTCL_T_NEW:-unset} $HOME ${ZTCL_T_GONE:-unset}"}]
T
check "a write to env reaches exec" "$(ZTCL_T_GONE=here ./tclsh env.tcl)" "new /changed unset"
check "the commands of stdin" "$(printf 'proc p {} {\n return 7\n}\nputs [p]\n' | ./tclsh8.6)" "7"
# A script file with CR LF line ends, and the platform of the host.
printf 'set x [list a \\\r\n b]\r\nputs [llength $x]\r\n' > crlf.tcl
check "a script with CR LF line ends" "$(./tclsh crlf.tcl)" "2"
echo 'puts [expr {$tcl_platform(os) ne "ztcl"}]' > os.tcl
check "the platform of the host" "$(./tclsh os.tcl)" "1"
printf 'proc f {} {error deep}\nf\n' > e.tcl
set +e
out=$(./tclsh e.tcl 2>&1); code=$?
set -e
check "the exit code of an error" "$code" "1"
check "the trace of an error" "$(printf '%s\n' "$out" | tail -1)" '    (file "e.tcl" line 2)'
set +e
"$runner" t.tcl > /dev/null 2>&1; code=$?
set -e
check "the name ztcl has no capability" "$code" "1"
exit "$bad"
