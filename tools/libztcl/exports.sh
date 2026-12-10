#!/bin/sh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Builds libztcl at each Tcl C API level (-Dtcl-api, ztcl#1360) and checks
# its exported names: a name of the stubs tables of one level only is an
# export of that level only. On Windows it also checks libtommath.dll of
# the levels 9.0 and 9.1.
# Use: tools/libztcl/exports.sh [zig]
# The names come from `nm -D --defined-only` on Linux, `nm -gU` on macOS,
# and `dumpbin -exports` on Windows (set DUMPBIN to its path).
# Exit status: 0 passed, 1 failed.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
zig="${1:-zig}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0
names() { # level prefix -> the exported names, one on each line
    case "$(uname)" in
    Darwin) nm -gU "$2/lib/libtcl$1.dylib" | awk '{print $3}' | sed 's/^_//' ;;
    MINGW* | MSYS* | CYGWIN*)
        dll="$(ls "$2"/bin/tcl*.dll)"
        MSYS2_ARG_CONV_EXCL='*' "${DUMPBIN:-dumpbin}" -nologo -exports "$(cygpath -w "$dll")" | awk '$1 ~ /^[0-9]+$/ && $3 ~ /^[0-9A-F]+$/ {print $4}' ;;
    *) nm -D --defined-only "$2/lib/libtcl$1.so" | awk '{print $3}' ;;
    esac
}
expect() { # level file has|lacks name...
    level="$1" file="$2" want="$3"
    shift 3
    for n in "$@"; do
        if grep -qx "$n" "$file"; then got=has; else got=lacks; fi
        if [ "$got" = "$want" ]; then
            echo "PASS: $level $want $n"
        else
            echo "FAIL: $level $got $n"
            fail=1
        fi
    done
}
for level in 8.6 9.0 9.1; do
    out="$tmp/$level"
    if ! (cd "$root" && "$zig" build libztcl -Dtcl-api="$level" -p "$out" >"$tmp/build-$level.log" 2>&1); then
        echo "FAIL: $level does not build"
        tail -20 "$tmp/build-$level.log"
        fail=1
        continue
    fi
    names "$level" "$out" | sort -u >"$tmp/names-$level"
    echo "$level: $(wc -l <"$tmp/names-$level" | tr -d ' ') names"
done
f="$tmp/names-8.6"
[ -s "$f" ] && expect 8.6 "$f" has Tcl_Eval Tcl_StaticPackage && expect 8.6 "$f" lacks Tcl_GetBoolFromObj mp_init TclBN_mp_to_ubin && expect 8.6 "$f" has TclBN_mp_init TclBN_mp_to_unsigned_bin_n TclBN_mp_unsigned_bin_size
f="$tmp/names-9.0"
[ -s "$f" ] && expect 9.0 "$f" has Tcl_EvalEx Tcl_GetBoolFromObj Tcl_GetString TclZipfs_Mount mp_init TclBN_mp_to_ubin && expect 9.0 "$f" lacks Tcl_Eval Tcl_StaticPackage Tcl_GetMonotonicTime
f="$tmp/names-9.1"
[ -s "$f" ] && expect 9.1 "$f" has Tcl_GetMonotonicTime Tcl_IsEmpty mp_init TclBN_mp_to_ubin && expect 9.1 "$f" lacks Tcl_GetString Tcl_GetBoolean
# libtommath.dll of the 9 levels on Windows (ztcl#1363).
case "$(uname)" in
MINGW* | MSYS* | CYGWIN*)
    for lv in 9.0 9.1; do
        dll="$tmp/$lv/bin/libtommath.dll"
        [ -f "$dll" ] || { echo "FAIL: $lv has no libtommath.dll"; fail=1; continue; }
        f="$tmp/tm-$lv"
        MSYS2_ARG_CONV_EXCL='*' "${DUMPBIN:-dumpbin}" -nologo -exports "$(cygpath -w "$dll")" | awk '$1 ~ /^[0-9]+$/ && $3 ~ /^[0-9A-F]+$/ {print $4}' | sort -u >"$f"
        [ -s "$f" ] || { echo "FAIL: $lv libtommath.dll has no exports"; fail=1; continue; }
        expect "$lv libtommath.dll" "$f" has mp_init mp_to_ubin mp_ubin_size mp_read_radix
        expect "$lv libtommath.dll" "$f" lacks TclBN_mp_init Tcl_EvalEx
    done
    [ -f "$tmp/8.6/bin/libtommath.dll" ] && { echo "FAIL: 8.6 has libtommath.dll"; fail=1; } ;;
esac
exit $fail
