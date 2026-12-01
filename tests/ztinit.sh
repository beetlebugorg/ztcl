#!/bin/sh
# The restart policy of ztinit (tools/boot/ztinit.zig) with a fake
# runtime: `ztinit --dry ROOT` runs the loop of the runtime with the
# folder ROOT as the root, with no mount and no power off.
#
#   tests/ztinit.sh
#
# It needs Linux on x86-64 or arm64.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
zig build ztinit
bin="$PWD/zig-out/bin/ztinit-$(uname -m)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/runtime" "$dir/app"
# The fake runtime: it writes its arguments to a line of args.txt, and
# ends with the code of that line of codes.txt. ztinit gives the runtime
# PATH=/runtime only, so the script uses only the builtins of sh.
cat > "$dir/runtime/ztk" <<'EOF'
#!/bin/sh
root=${0%/runtime/*}
echo "$*" >> "$root/args.txt"
n=0
while read -r _; do n=$((n + 1)); done < "$root/args.txt"
i=0
code=0
while read -r c; do
    i=$((i + 1))
    if [ "$i" -eq "$n" ]; then code=$c; break; fi
done < "$root/codes.txt"
if [ "$code" = kill ]; then kill -9 $$; fi
exit "$code"
EOF
chmod +x "$dir/runtime/ztk"

fails=0
lines() {
    if [ -f "$1" ]; then wc -l < "$1"; else echo 0; fi
}
# case_ NAME CONF CODES WANT_EXIT WANT_STARTS
case_() {
    printf '%b' "$2" > "$dir/app/boot.conf"
    printf '%b' "$3" > "$dir/codes.txt"
    rm -f "$dir/args.txt"
    set +e
    "$bin" --dry "$dir" > "$dir/out.txt" 2>&1
    got=$?
    set -e
    starts=$(lines "$dir/args.txt")
    if [ "$got" -eq "$4" ] && [ "$starts" -eq "$5" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: exit $got (want $4), starts $starts (want $5)"
        cat "$dir/out.txt"
        fails=$((fails + 1))
    fi
}

case_ "exit 0 powers off" 'boot gui\nallow event,clock\n' '0\n' 0 1
args=$(cat "$dir/args.txt" 2> /dev/null || true)
if [ "$args" = "--allow event,clock $dir/app/main.tcl" ]; then
    echo "ok   the arguments of the runtime"
else
    echo "FAIL the arguments of the runtime: $args"
    fails=$((fails + 1))
fi
case_ "restart 3 stops after 3 errors in a minute" 'restart 3\n' '1\n1\n1\n1\n' 1 3
case_ "restart always goes on to the exit 0" 'restart always\n' '1\n2\n1\n0\n' 0 4
case_ "restart never stops at the first error" 'restart never\n' '1\n' 1 1
case_ "a signal is an error" 'restart never\n' 'kill\n' 1 1

# A runtime that does not start is an error with its cause.
printf 'restart 2\nruntime /runtime/none\n' > "$dir/app/boot.conf"
set +e
"$bin" --dry "$dir" > "$dir/out.txt" 2>&1
got=$?
set -e
if [ "$got" -eq 1 ] && grep -q 'the runtime .*/runtime/none does not start: NOENT' "$dir/out.txt"; then
    echo "ok   a runtime that does not start is an error with its cause"
else
    echo "FAIL a runtime that does not start: exit $got"
    cat "$dir/out.txt"
    fails=$((fails + 1))
fi

printf 'boot tv\n' > "$dir/app/boot.conf"
set +e
"$bin" --dry "$dir" > "$dir/out.txt" 2>&1
got=$?
set -e
if [ "$got" -eq 2 ] && grep -q '/app/boot.conf:1: boot is gui or text' "$dir/out.txt"; then
    echo "ok   a bad boot.conf stops with its line"
else
    echo "FAIL a bad boot.conf: exit $got"
    cat "$dir/out.txt"
    fails=$((fails + 1))
fi
exit "$fails"
