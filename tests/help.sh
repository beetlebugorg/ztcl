#!/bin/sh
# Checks --help, -h, and an unknown flag of the ztcl runner and of each
# subcommand: the exit code and the first line.
#
#   tests/help.sh [ztcl]      (after: zig build)
#
# SPDX-License-Identifier: BSD-2-Clause
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
ztcl="${1:-$root/zig-out/bin/ztcl}"
[ -x "$ztcl" ] || { echo "SKIP: build ztcl first: zig build"; exit 77; }
fail=0
check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 (got '$2', want '$3')"; fail=1; fi
}
# The first line of the usage of each subcommand.
first_of() {
    case "$1" in
    version) echo "usage: ztcl version" ;;
    env) echo "usage: ztcl env ?-json | NAME ...?" ;;
    bug) echo "usage: ztcl bug ?--print?" ;;
    init) echo "usage: ztcl init ?--library? ?--tcl 8.6|9.1? ?--force? NAME|PATH" ;;
    run) echo "usage: ztcl run ?--allow LIST? ?--net POLICY? ?ARG ...?" ;;
    test) echo "usage: ztcl test ?FILE ...?" ;;
    build) echo "usage: ztcl build ?--target T? ?--runtime FILE? ?--allow LIST? ?--root PATH? ?--read-only A,B? ?--no-jit? ?--aot? ?--threads N ...?" ;;
    compile) echo "usage: ztcl compile --wasm ?--no-inline? ?--runtime FILE? ?--record FILE ...? -o OUT ?SCRIPT ...?" ;;
    bench) echo "usage: ztcl bench ?runner flags? ?-run PATTERN? ?-count N? ?-time DURATION? ?-json? ?-compare OLD.json? ?FILE ...?" ;;
    debug) echo "Use: ztcl debug [options] [runner options] script.tcl" ;;
    top) echo "usage: ztcl top ?--once | --json? ?--ascii? PID|ADDRESS" ;;
    code) echo "usage: ztcl code 'SCRIPT'         run the script and print each result" ;;
    esac
}
for flag in --help -h; do
    out="$("$ztcl" $flag)"; code=$?
    check "$flag status" "$code" "0"
    check "$flag first line" "$(printf '%s\n' "$out" | head -1)" "usage: ztcl ?flags? script.tcl ?flags? ?script.tcl ...?"
    case "$out" in *"--allow LIST"*"--help, -h"*"Docs: https://"*) echo "ok: $flag prints the flags and the link" ;; *) echo "FAIL: $flag does not print the flags: $out"; fail=1 ;; esac
    out="$("$ztcl" --allow clock $flag)"; code=$?
    check "$flag after a flag, status" "$code" "0"
    check "$flag after a flag, first line" "$(printf '%s\n' "$out" | head -1)" "usage: ztcl ?flags? script.tcl ?flags? ?script.tcl ...?"
    for sub in version env bug init run test build compile bench debug top code; do
        out="$("$ztcl" $sub $flag)"; code=$?
        check "$sub $flag status" "$code" "0"
        check "$sub $flag first line" "$(printf '%s\n' "$out" | head -1)" "$(first_of $sub)"
    done
    case "$("$ztcl" code $flag)" in *"grep PAT"*"digest "*) echo "ok: code $flag prints the commands" ;; *) echo "FAIL: code $flag prints no commands"; fail=1 ;; esac
done
out="$("$ztcl" --nosuchflag 2>&1)"; code=$?
check "unknown flag status" "$code" "2"
check "unknown flag first line" "$(printf '%s\n' "$out" | head -1)" "ztcl: unknown flag --nosuchflag"
case "$out" in *"usage: ztcl ?flags? script.tcl"*) echo "ok: an unknown flag prints the usage" ;; *) echo "FAIL: an unknown flag prints no usage"; fail=1 ;; esac
out="$("$ztcl" --mem 2>&1)"; code=$?
check "flag with no value, status" "$code" "2"
check "flag with no value, text" "$out" "ztcl: --mem needs a value"
exit $fail
