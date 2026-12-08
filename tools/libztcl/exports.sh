#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Builds libztcl at each Tcl C API level (-Dtcl-api, ztcl#1360) and checks
# its exported names: a name of the stubs tables of one level only is an
# export of that level only.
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
[ -s "$f" ] && expect 8.6 "$f" has Tcl_Eval Tcl_StaticPackage && expect 8.6 "$f" lacks Tcl_GetBoolFromObj
f="$tmp/names-9.0"
[ -s "$f" ] && expect 9.0 "$f" has Tcl_EvalEx Tcl_GetBoolFromObj Tcl_GetString TclZipfs_Mount && expect 9.0 "$f" lacks Tcl_Eval Tcl_StaticPackage Tcl_GetMonotonicTime
f="$tmp/names-9.1"
[ -s "$f" ] && expect 9.1 "$f" has Tcl_GetMonotonicTime Tcl_IsEmpty && expect 9.1 "$f" lacks Tcl_GetString Tcl_GetBoolean
exit $fail
