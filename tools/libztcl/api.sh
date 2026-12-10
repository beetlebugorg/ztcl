#!/bin/sh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The C test of the import table of Python's _tkinter at one Tcl C API
# level of libztcl (ztcl#1365): tests/libztcl/tkapi.c, built against the
# real headers of the release of LEVEL.
#
# Use: tools/libztcl/api.sh LEVEL [TCLSRC]
#
# LEVEL is 8.6, 9.0, or 9.1. TCLSRC is the folder of a Tcl source release
# of that level. Without it, 8.6 uses the headers of the kit
# (packaging/libztcl/include), and 9.0 and 9.1 download tcl.h,
# tclDecls.h, tclPlatDecls.h, tclTomMath.h, and tclTomMathDecls.h of the
# tag core-9-0-4 or core-9-1-0 into a temporary folder. That download is
# the only access to the network.
#
# Steps: build libztcl at LEVEL; compile tkapi.c; compare the Tcl names
# that the object imports with the import table of the level (a
# difference fails with the names); run it on libztcl and compare the
# output with tests/libztcl/tkapi.want. At 8.6 it also runs the same
# program on the libtcl of the host when one exists, and the outputs
# must be equal.
#
# The names come from `nm -u` on Linux and macOS, and from
# `dumpbin -symbols` on Windows (set DUMPBIN to its path). CC is the C
# compiler: cc by default, `zig cc` on Windows. ZIG is the zig program.
# Exit status: 0 passed, 1 failed, 2 usage.
set -u
level="${1:-}"
src="${2:-}"
case "$level" in
8.6 | 9.0 | 9.1) ;;
*)
    echo "usage: tools/libztcl/api.sh 8.6|9.0|9.1 [TCLSRC]" >&2
    exit 2
    ;;
esac
root="$(cd "$(dirname "$0")/../.." && pwd)"
zig="${ZIG:-zig}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
win=0
case "$(uname)" in MINGW* | MSYS* | CYGWIN*) win=1 ;; esac
headers="tcl.h tclDecls.h tclPlatDecls.h tclTomMath.h tclTomMathDecls.h"

# The headers.
inc="$tmp/include"
mkdir -p "$inc"
if [ -n "$src" ]; then
    for h in $headers; do
        cp "$src/generic/$h" "$inc/" || { echo "FAIL: $src/generic/$h is missing"; exit 1; }
    done
elif [ "$level" = 8.6 ]; then
    inc="$root/packaging/libztcl/include"
else
    tag="core-$(echo "$level" | tr . -)-$([ "$level" = 9.0 ] && echo 4 || echo 0)"
    for h in $headers; do
        if ! curl -fsSL --retry 2 -o "$inc/$h" "https://raw.githubusercontent.com/tcltk/tcl/$tag/generic/$h" 2>"$tmp/curl.log"; then
            echo "FAIL: no download of generic/$h of the tag $tag: $(cat "$tmp/curl.log")"
            echo "Give TCLSRC, the folder of a Tcl $level source release, when there is no network."
            exit 1
        fi
    done
fi

# libztcl at the level.
out="$tmp/out"
if ! (cd "$root" && "$zig" build libztcl -Dtcl-api="$level" -p "$out" >"$tmp/build.log" 2>&1); then
    echo "FAIL: $level does not build"
    tail -20 "$tmp/build.log"
    exit 1
fi

# The import table of the spec on beetlebugorg/ztk#880 with no Tk
# function, and Tcl_AttemptAlloc and Tcl_Free, which _tkinter.c of
# Python 3.14 calls as attemptckalloc and ckfree.
want="Tcl_CreateInterp Tcl_DeleteInterp Tcl_Init Tcl_FindExecutable Tcl_FinalizeThread
Tcl_CreateObjCommand Tcl_DeleteCommand Tcl_EvalFile Tcl_EvalObjEx Tcl_RecordAndEval
Tcl_ExprString Tcl_ExprLong Tcl_ExprDouble Tcl_ExprBoolean
Tcl_GetObjResult Tcl_SetObjResult Tcl_ResetResult Tcl_GetVar2 Tcl_GetVar2Ex Tcl_SetVar2 Tcl_SetVar2Ex Tcl_UnsetVar2
Tcl_GetInt Tcl_GetDouble Tcl_GetDoubleFromObj Tcl_GetWideIntFromObj Tcl_NewDoubleObj Tcl_NewWideIntObj
Tcl_GetBignumFromObj Tcl_NewBignumObj Tcl_GetObjType TclFreeObj
Tcl_GetCurrentThread Tcl_MutexLock Tcl_MutexUnlock Tcl_ConditionWait Tcl_ConditionNotify Tcl_ConditionFinalize
Tcl_ThreadQueueEvent Tcl_ThreadAlert Tcl_CreateTimerHandler Tcl_DeleteTimerHandler Tcl_DoOneEvent
Tcl_NewStringObj Tcl_GetStringFromObj Tcl_NewUnicodeObj Tcl_GetUnicodeFromObj Tcl_NewByteArrayObj
Tcl_NewListObj Tcl_ListObjLength Tcl_ListObjIndex Tcl_ListObjGetElements Tcl_SplitList Tcl_EvalObjv Tcl_GetThreadData
TclBN_mp_init TclBN_mp_clear TclBN_mp_read_radix Tcl_AttemptAlloc Tcl_Free"
[ $win = 0 ] && want="$want Tcl_CreateFileHandler Tcl_DeleteFileHandler"
if [ "$level" = 8.6 ]; then
    want="$want Tcl_Eval Tcl_GetString Tcl_GetStringResult Tcl_AddErrorInfo Tcl_GetBoolean Tcl_GetBooleanFromObj
Tcl_GetByteArrayFromObj Tcl_NewIntObj Tcl_NewLongObj Tcl_StaticPackage TclBN_mp_to_unsigned_bin_n TclBN_mp_unsigned_bin_size"
else
    want="$want Tcl_EvalEx Tcl_AppendObjToErrorInfo Tcl_GetBool Tcl_GetBoolFromObj Tcl_GetBytesFromObj Tcl_StaticLibrary
TclBN_mp_to_ubin TclBN_mp_ubin_size"
    [ $win = 1 ] && want="$want TclZipfs_Mount Tcl_Char16ToUtfDString Tcl_DStringInit Tcl_DStringFree"
fi
printf '%s\n' $want | sort -u >"$tmp/want.txt"

# The object and its Tcl imports.
fail=0
cc="${CC:-}"
[ -z "$cc" ] && { [ $win = 1 ] && cc="$zig cc" || cc=cc; }
o="$tmp/tkapi.o"
if ! $cc -c -I"$inc" -o "$o" "$root/tests/libztcl/tkapi.c" 2>"$tmp/cc.log" || [ -s "$tmp/cc.log" ]; then
    echo "FAIL: $level tkapi.c does not compile cleanly"
    cat "$tmp/cc.log"
    exit 1
fi
if [ $win = 1 ]; then
    MSYS2_ARG_CONV_EXCL='*' "${DUMPBIN:-dumpbin}" -nologo -symbols "$(cygpath -w "$o")" |
        awk '/UNDEF/ && /External/ {print $NF}' | sed 's/^__imp_//'
else
    nm -u "$o" | awk '{print $NF}' | sed 's/^_//'
fi | grep -E '^(Tcl|mp_)' | sort -u >"$tmp/got.txt"
if [ ! -s "$tmp/got.txt" ]; then
    echo "FAIL: $level no Tcl name in the imports of the object (set DUMPBIN on Windows)"
    exit 1
fi
if cmp -s "$tmp/want.txt" "$tmp/got.txt"; then
    echo "PASS: $level the object imports the $(wc -l <"$tmp/want.txt" | tr -d ' ') names of the table"
else
    echo "FAIL: $level the imports differ from the table"
    comm -23 "$tmp/want.txt" "$tmp/got.txt" | sed 's/^/  not imported: /'
    comm -13 "$tmp/want.txt" "$tmp/got.txt" | sed 's/^/  not in the table: /'
    fail=1
fi

# Runs the program `exe` in a folder of its own. The CR of Windows goes.
run() {
    mkdir -p "$tmp/run" && (cd "$tmp/run" && "$@" 2>&1) | tr -d '\r'
}
compare() { # name output-file
    if diff -u "$root/tests/libztcl/tkapi.want" "$2" >"$tmp/diff.txt"; then
        echo "PASS: $level $1 ($(grep -c '^ok' "$2") checks)"
    else
        echo "FAIL: $level $1"
        cat "$tmp/diff.txt"
        fail=1
    fi
}

# On libztcl.
if [ $win = 1 ]; then
    dll="tcl$(echo "$level" | tr -d .)"
    [ "$level" = 8.6 ] && dll=tcl86t
    $cc -o "$out/bin/tkapi.exe" "$o" "$out/lib/$dll.lib" 2>"$tmp/cc.log" &&
        run "$out/bin/tkapi.exe" >"$tmp/ztcl.txt"
else
    $cc -o "$tmp/tkapi" "$o" -L"$out/lib" -ltcl"$level" -lpthread -Wl,-rpath,"$out/lib" 2>"$tmp/cc.log" &&
        run "$tmp/tkapi" >"$tmp/ztcl.txt"
fi
if [ ! -f "$tmp/ztcl.txt" ]; then
    echo "FAIL: $level the program does not link"
    cat "$tmp/cc.log"
    exit 1
fi
compare libztcl "$tmp/ztcl.txt"

# On the libtcl of the host, at 8.6.
if [ "$level" = 8.6 ]; then
    host=""
    if [ $win = 1 ]; then
        # The Tcl of MSYS2 has its DLL and no import library for zig cc:
        # one comes from its exports.
        dll=/mingw64/bin/tcl86.dll
        if [ -f "$dll" ]; then
            { echo "LIBRARY tcl86.dll"; echo EXPORTS
              MSYS2_ARG_CONV_EXCL='*' "${DUMPBIN:-dumpbin}" -nologo -exports "$(cygpath -w "$dll")" |
                  awk '$1 ~ /^[0-9]+$/ && $3 ~ /^[0-9A-F]+$/ {print "  " $4}'; } >"$tmp/tcl86.def"
            "$zig" dlltool -m i386:x86-64 -d "$tmp/tcl86.def" -l "$tmp/tcl86.lib" &&
                $cc -o "$tmp/tkapi-host.exe" "$o" "$tmp/tcl86.lib" 2>"$tmp/cc.log" &&
                PATH="/mingw64/bin:$PATH" run "$tmp/tkapi-host.exe" >"$tmp/host.txt" && host="the Tcl of MSYS2"
        fi
    else
        libs="$(pkg-config --libs tcl8.6 2>/dev/null || pkg-config --libs tcl 2>/dev/null || true)"
        if [ -n "$libs" ] && $cc -o "$tmp/tkapi-host" "$o" $libs -lpthread 2>"$tmp/cc.log"; then
            run "$tmp/tkapi-host" >"$tmp/host.txt" && host="the libtcl of pkg-config"
        fi
    fi
    if [ -n "$host" ]; then
        compare "$host" "$tmp/host.txt"
    else
        echo "SKIP: 8.6 no libtcl8.6 of the host"
    fi
fi
exit $fail
