# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares the segmenters of ztcl::text with ICU on five texts of
# 1,000,000 bytes or more: English, French with accents, Chinese, Hindi,
# and emoji. It prints one TSV line per runtime, text, and unit: the
# count and the MB/s of UTF-8 input. ICU runs on UTF-16 that it gets
# before its clock starts. The texts come from a fixed seed
# (tools/lib/rng.tcl). The script writes them to OUT_DIR first.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh bench/text/run.tcl ?OUT_DIR?

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $top tools lib rng.tcl]
set out [expr {$argc > 0 ? [lindex $argv 0] : [file join $top zig-out text-bench]}]
file mkdir $out

set words [dict create \
    english {the quick brown fox jumps over lazy dog printer nozzle it's 3.14 e.g. layer} \
    french {l'été à côté naïve façade école très où Noël déjà} \
    chinese {打印 机 的 喷嘴 温度 层 我们 。 ，} \
    hindi {नमस्ते क्ष हिन्दी प्रिंटर ।} \
    emoji [list \U1F44D\U1F3FD \U1F468‍\U1F469‍\U1F467 \U1F1FA\U1F1F8 ❤️ ok \U1F600]]

rng::seed 511
foreach {name ws} $words {
    set parts {}
    set size 0
    while {$size < 1000000} {
        set n [rng::int 5 14]
        set sent {}
        for {set i 0} {$i < $n} {incr i} {lappend sent [rng::choice $ws]}
        set sent [string toupper [join $sent " "] 0 0]
        append sent [expr {$name ne "chinese" ? ". " : "。"}]
        if {[rng::real] < 0.1} {append sent \n}
        lappend parts $sent
        incr size [string length [encoding convertto utf-8 $sent]]
    }
    set f [open [file join $out $name.txt] wb]
    puts -nonewline $f [encoding convertto utf-8 [join $parts ""]]
    close $f
}

set texts {}
foreach t {english french chinese hindi emoji} {lappend texts [file join $out $t.txt]}
cd $top
puts -nonewline [exec zig build text-bench -- {*}$texts]
if {![catch {exec pkg-config --exists icu-uc}]} {
    set flags [exec pkg-config --cflags --libs icu-uc]
    exec cc -O2 bench/text/icu.c -o [file join $out icu-bench] {*}$flags
    foreach t {english french chinese hindi emoji} {
        set lines [exec [file join $out icu-bench] [file join $out $t.txt] 5]
        foreach line [split $lines \n] {
            puts [regsub "^icu\t" $line "icu\t$t\t"]
        }
    }
}
