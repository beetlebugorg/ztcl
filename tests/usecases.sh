#!/bin/sh
# Runs the examples of the use-case pages (examples/usecases/) and checks
# the facts that the pages give: the status of each plugin, the report of
# the metering host, the moves and the sums of the personal tools, the
# training runs, and the text generator.
#
#   tests/usecases.sh [ztcl]
#
# The default program is zig-out/bin/ztcl. Each example runs in a copy in
# a temporary folder. The level process runs when the host has it.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
top=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ztcl=$(CDPATH= cd -- "$(dirname -- "${1:-$top/zig-out/bin/ztcl}")" && pwd)/$(basename -- "${1:-ztcl}")
ex=$top/examples/usecases
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { # name, command
    if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi
}

# ---- untrusted-code: each plugin at each level of this host ----
mkdir "$tmp/plugin"
cp -r "$ex/untrusted-code" "$tmp/plugin/box"
echo "a secret" > "$tmp/plugin/secret.txt"
ln -s ../secret.txt "$tmp/plugin/box/escape.txt"
levels=interp
echo 'thread::create -isolation process' > "$tmp/probe.tcl"
if "$ztcl" --allow thread "$tmp/probe.tcl" > /dev/null 2>&1; then
    levels="interp process"
else
    echo "ok: untrusted-code: the level process is not on this host"
fi
for lv in $levels; do
    out=$(cd "$tmp/plugin/box" && "$ztcl" --root . --thread-mem 67108864 --allow thread,meter,file,channels \
        --tclsh host.tcl -isolation "$lv")
    line() { echo "$out" | grep "^$1 "; }
    check "untrusted-code $lv: title-case" 'line title-case | grep -q "ok .*The Quick Brown Fox"'
    check "untrusted-code $lv: word-stats" 'line word-stats | grep -q "ok .*12 words, 9 different"'
    check "untrusted-code $lv: spin stops at the compute limit" 'line spin | grep -q "compute  *100000000 units"'
    check "untrusted-code $lv: hog stops at the memory limit" 'line hog | grep -q "memory .*too much memory"'
    check "untrusted-code $lv: snoop reads its own folder" 'line snoop | grep -q "notes.txt: READ 46 bytes"'
    check "untrusted-code $lv: snoop reads no file outside it" '! line snoop | grep -Eq "(passwd|secret.txt|escape.txt|shadow): READ"'
    check "untrusted-code $lv: phone-home has no socket" 'line phone-home | grep -q "invalid command name \"socket\""'
done

# ---- metering: two runs give the same report ----
cp -r "$ex/metering" "$tmp/metering"
mkdir "$tmp/metering/out"
meter() {
    (cd "$tmp/metering" && "$ztcl" --gc off --thread-mem 67108864 --allow thread,meter,file,channels --root . \
        --tclsh host.tcl queue.txt "out/$1.json" "out/$1-times.json")
}
out=$(meter a)
meter b > /dev/null
check "metering: two runs give the same report" 'cmp -s "$tmp/metering/out/a.json" "$tmp/metering/out/b.json"'
check "metering: acme-primes" 'echo "$out" | grep -Eq "acme-primes.tcl +ok +195808 units"'
check "metering: initech-forever stops at its cap" 'echo "$out" | grep -Eq "initech-forever.tcl +compute-limit +750000 units"'
check "metering: initech-memory stops at the memory limit" 'echo "$out" | grep -Eq "initech-memory.tcl +memory-limit"'
check "metering: initech-small is refused" 'echo "$out" | grep -Eq "initech-small.tcl +refused"'
check "metering: the records verify" 'echo "$out" | grep -q "records: 7, verified with the public key: 7"'
check "metering: the totals of acme" 'echo "$out" | grep -Eq "tenant acme +budget +3000000 used +604125"'

# ---- personal-tools: the sorter and the CSV report ----
mkdir -p "$tmp/inbox/images" "$tmp/data"
(cd "$tmp/inbox" && touch "Holiday Photo.JPG" "Tax Return 2025.pdf" song.mp3 backup.tar.gz weird.xyz images/holiday-photo.jpg &&
    "$ztcl" --root . --allow file "$ex/personal-tools/sort-inbox.tcl" > /dev/null)
check "sort-inbox: a second photo gets a number" '[ -f "$tmp/inbox/images/holiday-photo-2.jpg" ]'
check "sort-inbox: .tar.gz stays whole" '[ -f "$tmp/inbox/archives/backup.tar.gz" ]'
check "sort-inbox: an unknown kind stays" '[ -f "$tmp/inbox/weird.xyz" ]'
check "sort-inbox: with no --allow the tool has no file command" \
    '(cd "$tmp/inbox" && "$ztcl" --root . "$ex/personal-tools/sort-inbox.tcl" 2>&1) | grep -q "invalid command name"'
cp "$ex/personal-tools/sample/bank.csv" "$tmp/data/"
out=$("$ztcl" --root "$tmp/data" --allow file,channels "$ex/personal-tools/csvlib.tcl" "$ex/personal-tools/csv-report.tcl")
check "csv-report: the totals" 'echo "$out" | grep -q "15 rows, 1 skipped, total 6484.56"'
check "csv-report: the JSON" 'grep -q "\"2026-09\": 2156.61" "$tmp/data/bank.report.json"'

# ---- train: the DSL with no capability ----
d=$ex/train
out=$("$ztcl" --compute 200000000 --mem 268435456 "$d/lib/tensor.tcl" "$d/lib/graph.tcl" "$d/lib/train.tcl" "$d/spirals.tcl")
check "spirals: the accuracy" 'echo "$out" | grep -q "accuracy on new points: 0.9980"'
check "spirals: no file command" 'echo "$out" | grep -q "open a file: 1 (invalid command name \"open\")"'
check "spirals: the compute limit stops the run" \
    '"$ztcl" --compute 1000000 "$d/lib/tensor.tcl" "$d/lib/graph.tcl" "$d/lib/train.tcl" "$d/spirals.tcl" 2>&1 | grep -q "compute limit reached"'
check "xor: the trained net" '"$ztcl" --allow file,channels "$d/xor.tcl" | grep -q "xor of (0 0) (0 1) (1 0) (1 1): 0 1 1 0"'

# ---- llm: a tiny random model gives the same text in each run ----
cp -r "$ex/llm" "$tmp/llm"
cd "$tmp/llm"
"$ztcl" --allow file,channels --tclsh tiny.tcl tiny.bin 7
# A vocabulary of 64 pieces in the format of tokenizer.bin of llama2.c.
cat > tok.tcl <<'EOF'
set pieces {<unk> <s> </s>}
foreach c [split " abcdefghijklmnopqrstuvwxyz.,!" ""] { lappend pieces $c }
foreach w {" the" " a" " cat" " dog" " sat" " on" " mat" " ran" "at" "og" "he" "in" "an" "on" "er" "re" "ed" "nd" "ou" "is" "it" "es" "ar" "or" "en" "st" "al" "le" "ng" " was" " big" " sun"} { lappend pieces $w }
set f [open tok.bin wb]
puts -nonewline $f [binary format i 8]
set i 0
foreach p [lrange $pieces 0 63] {
    puts -nonewline $f [binary format ri [expr {-$i * 1.0}] [string length $p]]$p
    incr i
}
close $f
EOF
"$ztcl" --allow file,channels --tclsh tok.tcl
gen() { "$ztcl" --allow file,channels "$@" --tclsh generate.tcl -model tiny.bin -tokenizer tok.bin -prompt "the cat" -seed 3 -steps 24; }
gen > a.txt
gen > b.txt
gen --no-jit > c.txt
check "llm: the text has the prompt and more" '[ "$(head -c 7 a.txt)" = "the cat" ] && [ "$(wc -c < a.txt)" -gt 9 ]'
check "llm: a second run gives the same bytes" 'cmp -s a.txt b.txt'
check "llm: the run with no JIT gives the same bytes" 'cmp -s a.txt c.txt'

[ "$fail" -eq 0 ] && echo "usecases: ok"
exit "$fail"
