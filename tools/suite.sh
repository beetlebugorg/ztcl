#!/bin/sh
# Runs test files of the Tcl source on ztcl and prints the counts.
#
#   tools/suite.sh [-a] [-j | -J | -n] [-i] [-g N] [-o file] [-p file] [-r runner]
#                  [-t tag | -s tests-dir]
#                  [file.test ...]
#
#   -r  The ztcl binary. The default is zig-out/bin/ztcl.
#   -t  A Tcl release tag. The script fetches it. The default is
#       core-8-6-16. The runner gets --tcl 8.6, or --tcl 9.1 with a tag
#       of Tcl 9, such as core-9-1-0.
#   -s  A folder of Tcl test files. It replaces -t.
#   -a  Runs each .test file of the folder.
#   -g  A count N: the runner starts a collection at each Nth allocation.
#   The JIT is on with its default options.
#   -j  Compiles each proc before its first run, with tier 1 only.
#   -J  Compiles each proc before its first run, and each loop after two
#       passes.
#   -n  Runs with no JIT.
#   -i  Runs each command in its plain form (--no-inline), to compare
#       the counts of each file with a normal run (ztcl#1241).
#   -o  Writes one line for each file and skip reason to this file:
#       `file<TAB>pass<TAB>fail<TAB>skip<TAB>status`, then
#       `file<TAB>skipped<TAB>reason<TAB>count`.
#   -p  Writes one line for each test to this file:
#       `file<TAB>kind<TAB>name<TAB>detail`. The kind is pass, fail, or
#       skip. The detail is the constraint of a skip, or the codes and
#       the start of the results of a failure.
#
# Prints one line for each file (the counts of the tests that pass,
# fail, and are skipped), then the totals. The compute limit stops a test that loops.
# The memory limit (2 GiB) stops a test that allocates without end.
# SPDX-License-Identifier: BSD-2-Clause
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The local zone of clock is the same on each machine: the zone of the
# tests of clock.test, with no TCL_TZ. The runner reads TZ (hostLocal of
# src/cli/main.zig), so the counts do not depend on /etc/localtime.
TZ=:America/Detroit
export TZ
unset TCL_TZ
tcl="$here/../zig-out/bin/ztcl"; tag=core-8-6-16; tests=; all=; log=; plog=; gc=
while getopts ajJnir:t:s:o:p:g: o; do
    case $o in
    r) tcl=$OPTARG ;;
    t) tag=$OPTARG ;;
    s) tests=$OPTARG ;;
    a) all=1 ;;
    g) gc="$gc --gc-stress $OPTARG" ;;
    i) gc="$gc --no-inline" ;;
    j) gc="$gc --jit-threshold 0 --no-jit-tier2" ;;
    J) gc="$gc --jit-threshold 0 --jit-tier2-count 2" ;;
    n) gc="$gc --no-jit" ;;
    o) log=$OPTARG; : > "$log" ;;
    p) plog=$OPTARG; : > "$plog" ;;
    *) exit 2 ;;
    esac
done
shift $((OPTIND - 1))
case $tag in
core-9-*) gc="$gc --tcl 9.1" ;;
*) gc="$gc --tcl 8.6" ;;
esac
if [ -z "$tests" ]; then
    src=$("$here/fetch-tcl.sh" "$tag") || exit 1
    tests="$src/tests"
fi
if [ -n "$all" ]; then
    set --
    for f in "$tests"/*.test; do set -- "$@" "${f##*/}"; done
fi
[ $# -eq 0 ] && set -- set.test incr.test if.test while.test for.test \
    foreach.test proc.test uplevel.test upvar.test expr.test list.test \
    lindex.test llength.test lrange.test linsert.test lreplace.test \
    lsearch.test join.test split.test concat.test append.test \
    string.test format.test switch.test eval.test parse.test \
    lmap.test apply.test rename.test error.test \
    lset.test namespace.test regexp.test binary.test info.test dict.test scan.test
caps=package,interp,clock,channels,file,event,socket,exec,thread
# thread-8.1 starts 10 threads at one time. The default limit is 8.
gc="$gc --threads 16"
# The script `ztclsh` runs in another folder, so the runner path is absolute.
case $tcl in /*) ;; *) tcl=$PWD/$tcl ;; esac
# Windows (Git Bash) runs no shell script as a program, so `ztclsh` is a
# copy of the runner, with its options in a file (ZTCL_SUITE_ARGS of
# src/cli/main.zig). Git Bash also turns a word as `/ztclsh` into a path
# below its own folder: the runner gets the paths of the root as they
# are.
win=
case $(uname -s) in
MINGW* | MSYS* | CYGWIN*)
    win=1
    export MSYS2_ARG_CONV_EXCL="/ztclsh;/usr/lib/tcl8.6"
    ;;
esac
# A time limit for one run. Without timeout(1), perl sets it and stops the
# process group of the run with exit status 124.
limit() {
    if command -v timeout >/dev/null 2>&1; then
        timeout "$@"
    else
        perl -e '$s = shift; $p = fork(); if (!$p) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127 }
            $SIG{ALRM} = sub { kill "KILL", -$p; waitpid($p, 0); exit 124 }; alarm $s; waitpid($p, 0);
            exit($? >> 8)' "$@"
    fi
}
# A system with no root folder jail runs the files with no `file` and no
# `exec`, so the runner has no --root.
jail=1
# The temp files go away on each exit, also after a signal.
probe= rec= root= hostf=
trap 'rm -rf -- ${probe:+"$probe"} ${rec:+"$rec"} ${hostf:+"$hostf"} ${root:+"$root" "$root.args" "$root.tmp"}' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
probe=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-suite.XXXXXX") || exit 1
: > "$probe/probe.tcl"
"$tcl" --root "$probe" "$probe/probe.tcl" >/dev/null 2>&1 || jail=
rm -rf -- "$probe"; probe=
[ -n "$jail" ] || caps=package,interp,clock,channels,event,socket
# The script that turns on the records of tools/tcltest.tcl.
if [ -n "$plog" ]; then
    rec=$(mktemp "${TMPDIR:-/tmp}/ztcl-suite-rec.XXXXXX") || exit 1
    echo 'set tt_record 1' > "$rec"
fi
# The host for the list of tests that hang there (tt_hangs of
# tools/tcltest.tcl).
if [ -n "$win" ]; then
    hostf=$(mktemp "${TMPDIR:-/tmp}/ztcl-suite-host.XXXXXX") || exit 1
    echo 'set tt_host windows' > "$hostf"
fi
tp=0; tf=0; ts=0
# Runs one test file. Sets raw (the output) and rc (the exit status).
run_file() {
    # A fresh root folder for each file, outside the repository.
    root=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-suite.XXXXXX") || exit 1
    # Git Bash names it below /tmp, a path of its own. The child ztclsh
    # reads the root from the file of ZTCL_SUITE_ARGS, so it gets the
    # path of Windows.
    [ -n "$win" ] && root=$(cygpath -m "$root")
    # The support scripts of the Tcl tests, as a copy in the root.
    cp -- "$tests"/*.tcl "$tests"/httpd "$root"/ 2>/dev/null
    # The test file is in the root folder too, and it runs by a name
    # relative to the root folder, so `info script` names the file there.
    cp -- "$tests/$f" "$root"/
    # The encoding files of Tcl, for a file that uses an encoding.
    # tools/tcltest.tcl sets tcl_library to /usr/lib/tcl8.6, and
    # `--library` sets it in a child `ztclsh`.
    enc="$tests/../library/encoding"
    if [ -n "$jail" ] && [ -d "$enc" ] && grep -qE 'encoding (convert|system|names)|-encoding [a-z]' "$tests/$f"; then
        mkdir -p "$root/usr/lib/tcl8.6" && cp -r -- "$enc" "$root/usr/lib/tcl8.6/"
    fi
    # `exec` runs only for the test files, in the root folder, with a
    # program list, a time limit, and an environment with no data of
    # the caller. `ztclsh` is the `tclsh` of the tests: this runner.
    # `/ztclsh` is a file below the root, so it goes in its own list.
    progs=cat,echo,sh,/bin/sh,sleep,ls,grep,fgrep,wc,id,groups,whoami,ps,kill,mknod,true,false
    set_exec="--exec-timeout 120000 --exec-env PATH=/usr/bin:/bin --exec-env HOME=$root --exec-env LANG=C --exec-allow $progs --exec-allow-root /ztclsh --exe-name /ztclsh"
    [ -n "$jail" ] || set_exec=
    if [ -n "$win" ]; then
        # The temporary files of exec (GetTempPathW) go in a folder of the
        # file: with no TMP, Windows gives its own folder.
        mkdir -p "$root.tmp"
        [ -n "$set_exec" ] && set_exec="$set_exec --exec-env ZTCL_SUITE_ARGS=$root.args --exec-env TMP=$root.tmp"
        cp -- "$tcl" "$root/ztclsh"
        # One word on each line: no word of these options has a space.
        printf '%s\n' $gc --compute 200000000 --mem 2147483648 --allow $caps --root "$root" $set_exec --library /usr/lib/tcl8.6 --tclsh > "$root.args"
    else
        cat > "$root/ztclsh" <<EOF
#!/bin/sh
exec "$tcl" $gc --compute 200000000 --mem 2147483648 --allow $caps --root "$root" $set_exec --library /usr/lib/tcl8.6 --cwd "\$PWD" --tclsh "\$@"
EOF
        chmod +x "$root/ztclsh"
    fi
    raw=$(cd "$root" && limit 1200 "$tcl" $gc --compute 200000000 --mem 2147483648 --allow $caps ${jail:+--root} ${jail:+"$root"} $set_exec --keep-going $rec $hostf "$here/tcltest.tcl" "$f" "$here/tcltest-end.tcl" 2>&1)
    rc=$?
    rm -rf -- "$root" "$root.args" "$root.tmp"; root=
}
# Tests that fail under load: the timing of sockets and of a nonblocking
# read. A run of the file with such a failure runs one more time, and the
# run with more passes counts, so the load of the machine does not
# change the comparison of two runs. "*" is any test of the file. A name
# needs the records of -p.
sensitive="socket.test:* chanio.test:chan-io-36.1"
load_failed() {
    for s in $sensitive; do
        [ "${s%%:*}" = "$1" ] || continue
        if [ "${s#*:}" = "*" ]; then
            [ "${2:-0}" -gt 0 ] && return 0
        else
            printf '%s\n' "$raw" | grep -qaF "$(printf 'tt\tfail\t%s\t' "${s#*:}")" && return 0
        fi
    done
    return 1
}
passes_of() {
    printf '%s\n' "$1" | grep -aE '^pass [0-9]+ fail' | tail -1 | awk '{print $2}'
}
fails_of() {
    printf '%s\n' "$1" | grep -aE '^pass [0-9]+ fail' | tail -1 | awk '{print $4}'
}
for f in "$@"; do
    run_file
    if load_failed "$f" "$(fails_of "$raw")"; then
        raw1=$raw; rc1=$rc
        run_file
        n1=$(passes_of "$raw1"); n2=$(passes_of "$raw")
        if [ "${n1:-0}" -ge "${n2:-0}" ]; then raw=$raw1; rc=$rc1; fi
    fi
    out=$(printf '%s\n' "$raw" | grep -aE '^pass [0-9]+ fail' | tail -1)
    printf '%-16s %s\n' "$f" "${out:-no result (the file stopped early or crashed, status $rc)}"
    p=0; x=0; y=0
    if [ -n "$out" ]; then
        read -r _ p _ x _ y _ <<EOF
$out
EOF
        tp=$((tp + p)); tf=$((tf + x)); ts=$((ts + y))
    fi
    if [ -n "$log" ]; then
        printf '%s\t%s\t%s\t%s\t%s\n' "$f" "$p" "$x" "$y" "$rc" >> "$log"
        printf '%s\n' "$raw" | grep -a '^skipped	' | sed "s|^skipped|$f	skipped|" >> "$log"
    fi
    if [ -n "$plog" ]; then
        printf '%s\n' "$raw" | grep -a '^tt	' | sed "s|^tt|$f|" >> "$plog"
    fi
done
printf '%-16s pass %d fail %d skip %d\n' total "$tp" "$tf" "$ts"
