#!/bin/sh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Builds libztcl at the levels 8.6, 9.0, and 9.1. At 9.0 and 9.1 it runs:
# tests/libztcl/size9.c, the Tcl_Size slots that _tkinter calls
# (ztcl#1361), tests/libztcl/new9.c, the entry points that only Tcl 9
# has (ztcl#1362), and tests/libztcl/tommath9.c, the bignum functions
# (ztcl#1363), through libtommath.dll on Windows. With TCL9_SRC, the
# folder of a Tcl 9.0 source release, it also builds a package with the
# stub libraries of Tcl 9 (tests/libztcl/stubs9ext.c) and loads it. At
# 8.6 it runs tests/libztcl/tommath86.c, the bignum functions of a
# _tkinter of 8.6 (ztcl#1968), with the headers of the kit. At each
# level it runs tests/libztcl/events.c, the event functions (ztcl#1969),
# tests/libztcl/limits.c, the limits of an interp on itself
# (ztcl#2568), and tests/libztcl/deleted.c, the delete procs of the
# commands of an interp (ztcl#2602).
# Use: tools/libztcl/size9.sh [zig]
# CC is the C compiler: cc by default, `zig cc` on Windows.
# Exit status: 0 passed, 1 failed.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
zig="${1:-zig}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0
for level in 8.6 9.0 9.1; do
    out="$tmp/$level"
    if ! (cd "$root" && "$zig" build libztcl -Dtcl-api="$level" -p "$out" >"$tmp/build.log" 2>&1); then
        echo "FAIL: $level does not build"
        tail -20 "$tmp/build.log"
        fail=1
        continue
    fi
    # At 8.6, the bignum functions that a _tkinter of 8.6 imports.
    tests="size9 new9 tommath9 events limits deleted"
    [ "$level" = 8.6 ] && tests="tommath86 events limits deleted"
    for t in $tests; do
        # tommath86 uses the headers of Tcl 8.6.16 of the kit.
        hdr=""
        [ "$t" = tommath86 ] && hdr="-I$root/packaging/libztcl/include"
        [ "$t$level" = deleted8.6 ] && hdr="-DTCL86"
        case "$(uname)" in
        MINGW* | MSYS* | CYGWIN*)
            # The DLL of 8.6 is tcl86t, the name of a Tcl with threads.
            dll="tcl$(echo "$level" | tr -d .)"
            [ "$level" = 8.6 ] && dll=tcl86t
            # tommath9 gets its mp_ functions from libtommath.dll, as a
            # _tkinter with TCL_WITH_EXTERNAL_TOMMATH does.
            tm=""
            [ "$t" = tommath9 ] && tm="$out/lib/libtommath.lib"
            ${CC:-$zig cc} -o "$out/bin/$t.exe" $hdr "$root/tests/libztcl/$t.c" $tm "$out/lib/$dll.lib" 2>"$tmp/cc.log" &&
                got="$(cd "$out/bin" && ./$t.exe 2>&1)" ;;
        *)
            ${CC:-cc} -o "$tmp/$t" $hdr "$root/tests/libztcl/$t.c" "$out/lib/libtcl$level".* -Wl,-rpath,"$out/lib" 2>"$tmp/cc.log" &&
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
    # The same cases on a real Tcl of the level, so that their logs stay
    # those of Tcl. TCL_REF is the folder of its library, else the linker
    # finds the one of the system.
    hdr=""
    [ "$level" = 8.6 ] && hdr="-DTCL86"
    if ${CC:-cc} -o "$tmp/deleted-ref" $hdr "$root/tests/libztcl/deleted.c" ${TCL_REF:+-L"$TCL_REF" -Wl,-rpath,"$TCL_REF"} "-ltcl$level" 2>/dev/null; then
        if got="$("$tmp/deleted-ref" 2>&1)"; then
            echo "PASS: $level deleted on the real Tcl"
        else
            echo "FAIL: $level deleted on the real Tcl"
            printf '%s\n' "$got" | grep -v '^ok'
            fail=1
        fi
        got=
    else
        echo "SKIP: $level deleted on the real Tcl (none here; TCL_REF is the folder of its library)"
    fi
    [ "$level" = 8.6 ] && continue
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
