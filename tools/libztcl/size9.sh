#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Builds libztcl at the levels 9.0 and 9.1 and runs two tests on each:
# tests/libztcl/size9.c, the Tcl_Size slots that _tkinter calls
# (ztcl#1361), and tests/libztcl/new9.c, the entry points that only Tcl 9
# has (ztcl#1362).
# Use: tools/libztcl/size9.sh [zig]
# CC is the C compiler: cc by default, `zig cc` on Windows.
# Exit status: 0 passed, 1 failed.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
zig="${1:-zig}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0
for level in 9.0 9.1; do
    out="$tmp/$level"
    if ! (cd "$root" && "$zig" build libztcl -Dtcl-api="$level" -p "$out" >"$tmp/build.log" 2>&1); then
        echo "FAIL: $level does not build"
        tail -20 "$tmp/build.log"
        fail=1
        continue
    fi
    for t in size9 new9; do
        case "$(uname)" in
        MINGW* | MSYS* | CYGWIN*)
            dll="tcl$(echo "$level" | tr -d .)"
            ${CC:-$zig cc} -o "$out/bin/$t.exe" "$root/tests/libztcl/$t.c" "$out/lib/$dll.lib" 2>"$tmp/cc.log" &&
                got="$(cd "$out/bin" && ./$t.exe 2>&1)" ;;
        *)
            ${CC:-cc} -o "$tmp/$t" "$root/tests/libztcl/$t.c" "$out/lib/libtcl$level".* -Wl,-rpath,"$out/lib" 2>"$tmp/cc.log" &&
                got="$("$tmp/$t" 2>&1)" ;;
        esac
        status=$?
        # The status of the test, not of a pipe: the CR of Windows goes here.
        got="$(printf '%s\n' "${got:-}" | tr -d '\r')"
        if [ ! -s "$tmp/cc.log" ] && [ $status -eq 0 ]; then
            echo "PASS: $level $t ($(printf '%s\n' "$got" | grep -c '^ok') checks)"
        else
            echo "FAIL: $level $t"
            cat "$tmp/cc.log"
            printf '%s\n' "${got:-}" | grep -v '^ok'
            fail=1
        fi
        got=
        : >"$tmp/cc.log"
    done
done
exit $fail
