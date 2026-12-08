#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Builds libztcl at the levels 9.0 and 9.1 and runs these tests on each:
# tests/libztcl/size9.c, the Tcl_Size slots that _tkinter calls
# (ztcl#1361), tests/libztcl/new9.c, the entry points that only Tcl 9
# has (ztcl#1362), and tests/libztcl/tommath9.c, the bignum functions
# (ztcl#1363), through libtommath.dll on Windows. With TCL9_SRC, the
# folder of a Tcl 9.0 source release, it also builds a package with the
# stub libraries of Tcl 9 (tests/libztcl/stubs9ext.c) and loads it.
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
    for t in size9 new9 tommath9; do
        case "$(uname)" in
        MINGW* | MSYS* | CYGWIN*)
            dll="tcl$(echo "$level" | tr -d .)"
            # tommath9 gets its mp_ functions from libtommath.dll, as a
            # _tkinter with TCL_WITH_EXTERNAL_TOMMATH does.
            tm=""
            [ "$t" = tommath9 ] && tm="$out/lib/libtommath.lib"
            ${CC:-$zig cc} -o "$out/bin/$t.exe" "$root/tests/libztcl/$t.c" $tm "$out/lib/$dll.lib" 2>"$tmp/cc.log" &&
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
    # A package built with the stub libraries and the headers of Tcl 9
    # (tests/libztcl/stubs9ext.c), loaded by tests/libztcl/stubhost9.c.
    src="${TCL9_SRC:-}"
    if [ -z "$src" ] || [ ! -f "$src/generic/tclStubLib.c" ]; then
        echo "SKIP: $level stubs9 (set TCL9_SRC to the folder of a Tcl 9.0 source release)"
        continue
    fi
    inc="-DUSE_TCL_STUBS -I$src/generic -I$src/libtommath"
    stub="$src/generic/tclStubLib.c $src/generic/tclTomMathStubLib.c"
    case "$(uname)" in
    MINGW* | MSYS* | CYGWIN*)
        dll="tcl$(echo "$level" | tr -d .)"
        ext="$out/bin/stubs9ext.dll"
        ${CC:-$zig cc} -shared -o "$ext" $inc -I"$src/win" "$root/tests/libztcl/stubs9ext.c" $stub 2>"$tmp/cc.log" &&
            ${CC:-$zig cc} -o "$out/bin/stubhost9.exe" "$root/tests/libztcl/stubhost9.c" "$out/lib/$dll.lib" 2>>"$tmp/cc.log" &&
            got="$(cd "$out/bin" && ./stubhost9.exe "$(cygpath -m "$ext")" 2>&1)" ;;
    *)
        ext="$tmp/stubs9ext.so"
        ${CC:-cc} -shared -fPIC -o "$ext" $inc -I"$src/unix" "$root/tests/libztcl/stubs9ext.c" $stub 2>"$tmp/cc.log" &&
            ${CC:-cc} -o "$tmp/stubhost9" "$root/tests/libztcl/stubhost9.c" "$out/lib/libtcl$level".* -Wl,-rpath,"$out/lib" 2>>"$tmp/cc.log" &&
            got="$("$tmp/stubhost9" "$ext" 2>&1)" ;;
    esac
    status=$?
    got="$(printf '%s\n' "${got:-}" | tr -d '\r')"
    if [ ! -s "$tmp/cc.log" ] && [ $status -eq 0 ]; then
        echo "PASS: $level stubs9 ($(printf '%s\n' "$got" | grep -c '^ok') checks)"
    else
        echo "FAIL: $level stubs9"
        cat "$tmp/cc.log"
        printf '%s\n' "${got:-}" | grep -v '^ok'
        fail=1
    fi
    got=
    : >"$tmp/cc.log"
done
exit $fail
