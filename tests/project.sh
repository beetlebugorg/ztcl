#!/bin/sh
# The commands of a project, as the README of the template gives them:
# ztcl init makes a tool, ztcl run runs it, ztcl test passes, and
# ztcl build with no argument writes build/NAME, a program that prints
# what ztcl run prints (with the files of `files` in it). A library has
# no program to build, and a folder with no project gives the usage.
#
#   tests/project.sh [ztcl]
#
# SPDX-License-Identifier: BSD-2-Clause
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
z="${1:-$root/zig-out/bin/ztcl}"
case "$z" in /*) ;; *) z="$PWD/$z" ;; esac
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got [$2], want [$3]"; fail=1; fi; }

cd "$work" && "$z" init hello > /dev/null
cd "$work/hello"
check "ztcl run" "$("$z" run 2>&1)" "hello, world"
"$z" test > /dev/null 2>&1; check "ztcl test" "$?" 0
"$z" build > /dev/null 2>&1; check "ztcl build" "$?" 0
exe=build/hello
[ -f build/hello.exe ] && exe=build/hello.exe
check "the program of ztcl build" "$("./$exe" 2>&1)" "hello, world"

cd "$work" && "$z" init --library lib1 > /dev/null
cd "$work/lib1"
"$z" build > /dev/null 2>&1; check "ztcl build of a library" "$?" 2

mkdir "$work/empty" && cd "$work/empty"
"$z" build > /dev/null 2>&1; check "ztcl build with no project" "$?" 2
exit $fail
