#!/bin/sh
# Builds the test program tests/libztcl/embed.c twice, against the
# libtcl8.6 of the host and against libztcl, and compares the output and
# the exit code of each case.
#   tools/libztcl/check.sh [LIBDIR]
# LIBDIR has libtcl8.6.so of `zig build libztcl` (default zig-out/lib).
# The headers and libtcl8.6 come from the tclConfig.sh of the tclsh of
# the host. TCLSH names that tclsh (default tclsh). CC names the C
# compiler (default cc).
# On Windows (Git Bash, with a tclsh86 of MSYS2 MINGW64 as TCLSH)
# LIBDIR has the tcl86t.lib of libztcl, and its tcl86t.dll is in the bin
# folder next to it. That Tcl has no headers or import library, so both
# programs use the tcl.h of libztcl, and the program of the host links an
# import library of the names it uses. Each program runs from a folder
# of its own, so it loads its own Tcl. The C library and Tcl on
# Windows end a line with CR LF, so the outputs are compared with no CR.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
lib=$(CDPATH= cd -- "${1:-$root/zig-out/lib}" && pwd)
tclsh=${TCLSH:-tclsh}
# The C compiler: cc, or zig cc when the host has no cc (the container
# of the self-hosted runner).
if [ -n "${CC:-}" ]; then cc=$CC; elif command -v cc > /dev/null; then cc=cc; else cc="${ZIG:-zig} cc"; fi
win=
case $(uname -s) in MINGW* | MSYS*) win=1 ;; esac
if [ -z "$win" ]; then
  cfg=$(echo 'puts [info library]' | "$tclsh")/tclConfig.sh
  for c in "$cfg" /usr/lib/tclConfig.sh /usr/lib/tcl8.6/tclConfig.sh /usr/lib/x86_64-linux-gnu/tcl8.6/tclConfig.sh /usr/local/lib/tclConfig.sh /opt/homebrew/lib/tclConfig.sh; do
    [ -f "$c" ] && { cfg=$c; break; }
  done
  . "$cfg"
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
src=$root/tests/libztcl
if [ -n "$win" ]; then
  cc="${ZIG:-zig} cc -target x86_64-windows-gnu"
  inc="-I$root/zig-out/include"
  mkdir "$out/tcl" "$out/ztcl"
  # The names of Tcl that embed.c uses: a link with no Tcl library
  # names each one.
  # shellcheck disable=SC2086
  names=$($cc -O1 $inc "$src/embed.c" -o "$out/none.exe" 2>&1 | sed -n 's/.*undefined symbol: __declspec(dllimport) //p' | sort -u)
  # The Tcl of the host is the tcl86*.dll in the folder of its tclsh,
  # and it loads from there.
  bin=$(dirname -- "$(command -v "$tclsh")")
  hostdll=$(cd "$bin" && ls tcl86*.dll | head -1)
  { echo "LIBRARY $hostdll"; echo "EXPORTS"; echo "$names"; } > "$out/tclhost.def"
  "${ZIG:-zig}" dlltool -d "$out/tclhost.def" -l "$out/libtclhost.a" -m i386:x86-64
  # shellcheck disable=SC2086
  $cc -O1 -Wall $inc "$src/embed.c" -o "$out/tcl/embed-tcl.exe" -L"$out" -ltclhost
  # shellcheck disable=SC2086
  $cc -O1 -Wall $inc "$src/embed.c" -o "$out/ztcl/embed-ztcl.exe" -L"$lib" -ltcl86t
  cp "$lib/../bin/tcl86t.dll" "$out/ztcl/"
  # A C package built with the stub library of the kit, for `load`.
  # shellcheck disable=SC2086
  $cc -O1 -Wall -shared -DUSE_TCL_STUBS $inc "$src/kit/kitext.c" -o "$out/kitext.dll" -L"$lib" -ltclstub8.6
  PATH="$bin:$PATH"
else
  # shellcheck disable=SC2086
  $cc -O1 -Wall $TCL_INCLUDE_SPEC "$src/embed.c" -o "$out/embed-tcl" $TCL_LIB_SPEC
  # shellcheck disable=SC2086
  $cc -O1 -Wall $TCL_INCLUDE_SPEC "$src/embed.c" -o "$out/embed-ztcl" -L"$lib" -ltcl8.6 -Wl,-rpath,"$lib"
fi
# The program of libztcl must load the libtcl8.6.so of LIBDIR.
if [ -z "$win" ] && command -v ldd > /dev/null; then
  ldd "$out/embed-ztcl" | grep -q "$lib/libtcl8.6.so" || { echo "embed-ztcl does not load $lib/libtcl8.6.so"; exit 1; }
fi
cp "$src/embed.tcl" "$out/embed.tcl"
cp "$src/paths.tcl" "$out/paths.tcl"
printf 'puts [sum 4 5]\nset x 7\nerror boom\nputs "x $x [rev {1 2 3}]"\nproc p {} {\n  return multi\n}\nputs [p]\n' > "$out/stdin.txt"
printf 'puts start\nerror "the end"\n' > "$out/fail.tcl"
fail=0
n=0
run() {
  name=$1
  shift
  n=$((n + 1))
  for v in tcl ztcl; do
    code=0
    prog=./embed-$v
    [ -n "$win" ] && prog=./$v/embed-$v.exe
    (cd "$out" && "$prog" "$@" < "$out/in" > "$out/$v.out" 2>&1) || code=$?
    echo "exit $code" >> "$out/$v.out"
  done
  [ -n "$win" ] && sed -i 's/\r$//' "$out/tcl.out" "$out/ztcl.out"
  if diff -u "$out/tcl.out" "$out/ztcl.out" > "$out/diff"; then
    echo "$name: ok"
  else
    echo "$name: differs"
    sed "s|$out|OUT|g" "$out/diff"
    fail=1
  fi
}
: > "$out/in"
run script embed.tcl a b c
run exit embed.tcl exit 3
run error fail.tcl
run eval -eval 'set out [rev [list [sum 1 2] x]]; string length $out'
run eval-error -eval 'sum 1 two'
run vargs -eval 'set out [vargs]'
run paths paths.tcl
run eval-code -eval 'catch {error boom {} {MY CODE}} m o; set out [list $m [dict get $o -errorcode] $::errorCode]'
if [ -n "$win" ]; then
  run load -eval 'load ./kitext.dll Kitext; set out [list [kitext_sum 1 2 40] [kitext_join a {b c}] [catch {kitext_sum x} m] $m [kitext_wide h\u00e9\u4e2d]]'
  run wide -eval 'set out [list [wide h\u00e9\u4e2d] [wide abc 4] [wide {}]]'
fi
# The array env has the environment of the process, and exec passes it
# to the program with the changes of the script.
ZT_CHECK_ENV=from-env
export ZT_CHECK_ENV
echo_env='sh -c {echo $ZT_CHECK_ENV $ZT_SET}'
[ -n "$win" ] && echo_env='cmd.exe /c echo %ZT_CHECK_ENV% %ZT_SET%'
run env -eval "set env(ZT_SET) set; set out [list \$::env(ZT_CHECK_ENV) [string trim [exec $echo_env]]]"
cp "$out/stdin.txt" "$out/in"
run stdin
exit $fail
