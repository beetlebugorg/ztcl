# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the examples of the use-case pages (examples/usecases/) and checks
# the facts that the pages give: the status of each plugin, the report of
# the metering host, the moves and the sums of the personal tools, the
# training runs, and the text generator.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/usecases.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl. Each example runs in a copy in
# a temporary folder. The level process runs when the host has it.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]]
set ex [file join $top examples usecases]
set tmp [run::tmpdir ztcl-usecases]
set fail 0

proc check {name ok} {
    if {$ok} {puts "ok: $name"} else {puts "FAIL: $name"; set ::fail 1}
}
# The output of a program, with the standard error mixed in.
# Each example has 300 s: a script that waits forever, such as a watch
# loop with the event loop on, fails the check and stops no land.
proc out {args} {lindex [run::go -timeout 300 {*}$args] 1}
proc has {text re} {regexp -- $re $text}
# The first line of TEXT that starts with PREFIX and a space.
proc line {text prefix} {
    foreach l [split $text \n] {
        if {[string first "$prefix " $l] == 0} {return $l}
    }
    return ""
}
proc bytes {path} {run::readBinary $path}
proc put {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}
proc inDir {dir script} {
    set old [pwd]
    cd $dir
    try {uplevel 1 $script} finally {cd $old}
}

# ---- untrusted-code: each plugin at each level of this host ----
file mkdir $tmp/plugin
file copy $ex/untrusted-code $tmp/plugin/box
put $tmp/plugin/secret.txt "a secret\n"
exec ln -s ../secret.txt $tmp/plugin/box/escape.txt
# On Windows a symbolic link needs a privilege, and the ln of Git makes a
# copy without it. A copy is a file inside the folder, so it goes.
if {[file type $tmp/plugin/box/escape.txt] ne "link"} {
    file delete $tmp/plugin/box/escape.txt
    puts "ok: untrusted-code: no symbolic link on this host"
}
set levels interp
put $tmp/probe.tcl "thread::create -isolation process\n"
if {[lindex [run::go $ztcl --allow thread $tmp/probe.tcl] 0] == 0} {
    lappend levels process
} else {
    puts "ok: untrusted-code: the level process is not on this host"
}
foreach lv $levels {
    set o [inDir $tmp/plugin/box {
        out $ztcl --root . --thread-mem 67108864 --allow thread,meter,file,channels --tclsh host.tcl -isolation $lv
    }]
    check "untrusted-code $lv: title-case" [has [line $o title-case] {ok .*The Quick Brown Fox}]
    check "untrusted-code $lv: word-stats" [has [line $o word-stats] {ok .*12 words, 9 different}]
    check "untrusted-code $lv: spin stops at the compute limit" [has [line $o spin] {compute  *100000000 units}]
    check "untrusted-code $lv: hog stops at the memory limit" [has [line $o hog] {memory .*too much memory}]
    check "untrusted-code $lv: snoop reads its own folder" [has [line $o snoop] {notes.txt: READ 46 bytes}]
    check "untrusted-code $lv: snoop reads no file outside it" [expr {![has [line $o snoop] {(passwd|secret.txt|escape.txt|shadow): READ}]}]
    check "untrusted-code $lv: phone-home has no socket" [has [line $o phone-home] {invalid command name "socket"}]
}

# ---- metering: two runs give the same report ----
file copy $ex/metering $tmp/metering
file mkdir $tmp/metering/out
proc meter {name} {
    global ztcl tmp
    inDir $tmp/metering {
        out $ztcl --gc off --thread-mem 67108864 --allow thread,meter,file,channels --root . \
            --tclsh host.tcl queue.txt out/$name.json out/$name-times.json
    }
}
set o [meter a]
meter b
check "metering: two runs give the same report" [expr {[bytes $tmp/metering/out/a.json] eq [bytes $tmp/metering/out/b.json]}]
check "metering: acme-primes" [has $o {(^|\n)[^\n]*acme-primes.tcl +ok +195808 units}]
check "metering: initech-forever stops at its cap" [has $o {initech-forever.tcl +compute-limit +750000 units}]
check "metering: initech-memory stops at the memory limit" [has $o {initech-memory.tcl +memory-limit}]
check "metering: initech-small is refused" [has $o {initech-small.tcl +refused}]
check "metering: the records verify" [has $o {records: 7, verified with the public key: 7}]
check "metering: the totals of acme" [has $o {tenant acme +budget +3000000 used +604125}]

# ---- personal-tools: the sorter and the CSV report ----
file mkdir $tmp/inbox/images $tmp/data
inDir $tmp/inbox {
    foreach n {"Holiday Photo.JPG" "Tax Return 2025.pdf" song.mp3 backup.tar.gz weird.xyz images/holiday-photo.jpg} {
        close [open $n w]
    }
    out $ztcl --root . --allow file --deny event $ex/personal-tools/sort-inbox.tcl
}
check "sort-inbox: a second photo gets a number" [file isfile $tmp/inbox/images/holiday-photo-2.jpg]
check "sort-inbox: .tar.gz stays whole" [file isfile $tmp/inbox/archives/backup.tar.gz]
check "sort-inbox: an unknown kind stays" [file isfile $tmp/inbox/weird.xyz]
check "sort-inbox: with no --allow the tool has no file command" \
    [has [inDir $tmp/inbox {out $ztcl --root . $ex/personal-tools/sort-inbox.tcl}] {invalid command name}]
file copy $ex/personal-tools/sample/bank.csv $tmp/data/
set o [out $ztcl --root $tmp/data --allow file,channels --scripts $ex/personal-tools/csvlib.tcl $ex/personal-tools/csv-report.tcl]
check "csv-report: the totals" [has $o {15 rows, 1 skipped, total 6484.56}]
check "csv-report: the JSON" [has [bytes $tmp/data/bank.report.json] {"2026-09": 2156.61}]

# ---- train: the DSL with no capability ----
set d $ex/train
set libs [list $d/lib/tensor.tcl $d/lib/graph.tcl $d/lib/train.tcl $d/spirals.tcl]
set o [out $ztcl --compute 200000000 --mem 268435456 --scripts {*}$libs]
check "spirals: the accuracy" [has $o {accuracy on new points: 0.9980}]
check "spirals: no file command" [has $o {open a file: 1 \(invalid command name "open"\)}]
check "spirals: the compute limit stops the run" \
    [has [out $ztcl --compute 1000000 --scripts {*}$libs] {compute limit reached}]
check "xor: the trained net" [has [out $ztcl --allow file,channels $d/xor.tcl] {xor of \(0 0\) \(0 1\) \(1 0\) \(1 1\): 0 1 1 0}]

# ---- llm: a tiny random model gives the same text in each run ----
file copy $ex/llm $tmp/llm
cd $tmp/llm
out $ztcl --allow file,channels --tclsh tiny.tcl tiny.bin 7
# A vocabulary of 64 pieces in the format of tokenizer.bin of llama2.c.
put tok.tcl {set pieces {<unk> <s> </s>}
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
}
out $ztcl --allow file,channels --tclsh tok.tcl
proc gen {args} {
    global ztcl
    lindex [run::go -err drop $ztcl --allow file,channels {*}$args --tclsh generate.tcl \
        -model tiny.bin -tokenizer tok.bin -prompt "the cat" -seed 3 -steps 24] 1
}
set a [gen]
set b [gen]
set c [gen --no-jit]
check "llm: the text has the prompt and more" [expr {[string range $a 0 6] eq "the cat" && [string length $a] > 9}]
check "llm: a second run gives the same bytes" [expr {$a eq $b}]
check "llm: the run with no JIT gives the same bytes" [expr {$a eq $c}]

cd $top
file delete -force $tmp
run::cleanup
if {!$fail} {puts "usecases: ok"}
exit $fail
