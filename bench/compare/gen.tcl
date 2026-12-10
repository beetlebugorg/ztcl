# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the input files of the comparison benchmarks.
#
#   ztcl --allow file,channels --tclsh bench/compare/gen.tcl OUT_DIR ?SCALE?
#
# SCALE 1 gives the sizes of the published results. A smaller SCALE,
# such as 0.01, gives small files for the output check. The files come
# from a fixed seed (tools/lib/rng.tcl), so each run gives the same bytes.

source [file join [file dirname [file normalize [info script]]] .. .. tools lib rng.tcl]

proc zipf {n} {
    set w {}
    for {set k 1} {$k <= $n} {incr k} {lappend w [expr {1.0 / ($k ** 1.1)}]}
    return $w
}

proc word {lo hi} {
    set n [rng::int $lo $hi]
    set s ""
    for {set i 0} {$i < $n} {incr i} {
        append s [string index abcdefghijklmnopqrstuvwxyz [expr {[rng::next] % 26}]]
    }
    return $s
}

proc cap {s} {return [string toupper $s 0 0]}

proc writefile {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}

proc gen_bytes {out scale} {
    rng::seed 1
    writefile [file join $out bytes.bin] [rng::bytes [expr {max(1024, int((16 << 20) * $scale))}]]
}

# About 25 MB at scale 1. The strings are ASCII letters, digits, and
# spaces, so each language writes the same bytes back. The text has the
# layout of a JSON writer with an indent of 2.
proc gen_json {out scale} {
    rng::seed 2
    set cities {}
    for {set i 0} {$i < 300} {incr i} {lappend cities [cap [word 4 10]]}
    set tags {}
    for {set i 0} {$i < 50} {incr i} {lappend tags [word 3 8]}
    set target [expr {int(25000000 * $scale)}]
    set size 0
    set recs {}
    set i 0
    while {$size < $target} {
        set name "[cap [word 3 9]] [cap [word 4 11]]"
        set email "[word 4 10]@[word 4 8].org"
        set active [expr {[rng::real] < 0.7 ? "true" : "false"}]
        set score [rng::int -1000 100000]
        set tg [rng::sample $tags [rng::int 0 4]]
        set city [rng::choice $cities]
        set zip [format %05d [rng::int 0 99999]]
        if {[llength $tg]} {
            set tl "\[\n[join [lmap t $tg {string cat {      } \"$t\"}] ",\n"]\n    \]"
        } else {
            set tl "\[\]"
        }
        set r "  \{\n    \"id\": $i,\n    \"name\": \"$name\",\n    \"email\": \"$email\",\n    \"active\": $active,\n    \"score\": $score,\n    \"tags\": $tl,\n    \"address\": \{\n      \"city\": \"$city\",\n      \"zip\": \"$zip\"\n    \}\n  \}"
        lappend recs $r
        # The size of one record at indent 0, plus 4, as the old tool counted.
        incr size [expr {[string length $r] - 2 * [llength [split $r \n]] + 2 + 4}]
        incr i
    }
    writefile [file join $out data.json] "\[\n[join $recs ",\n"]\n\]\n"
}

proc gen_log {out scale} {
    rng::seed 3
    set paths /
    for {set i 0} {$i < 299} {incr i} {
        set parts {}
        for {set j [rng::int 1 3]} {$j > 0} {incr j -1} {lappend parts [word 3 8]}
        lappend paths /[join $parts /]
    }
    set pw [rng::cum [zipf [llength $paths]]]
    set statuses {200 304 404 301 500 403}
    set sw [rng::cum {80 8 6 3 2 1}]
    set methods {GET GET GET POST HEAD}
    set agents {"Mozilla/5.0 (X11; Linux x86_64)" curl/8.11.0 "Mozilla/5.0 (Macintosh)" Go-http-client/1.1}
    set n [expr {max(1000, int(200000 * $scale))}]
    set lines {}
    for {set i 0} {$i < $n} {incr i} {
        set ip "[rng::int 1 223].[rng::int 0 255].[rng::int 0 255].[rng::int 1 254]"
        set sec [expr {$i * 86400 / $n}]
        set ts [format {27/Nov/2026:%02d:%02d:%02d +0000} [expr {$sec / 3600}] [expr {$sec / 60 % 60}] [expr {$sec % 60}]]
        set p [lindex $paths [rng::pick $pw]]
        if {[rng::real] < 0.1} {append p ?q=[word 2 6]}
        set st [lindex $statuses [rng::pick $sw]]
        set size [expr {$st eq "304" ? "-" : [rng::int 100 90000]}]
        lappend lines "$ip - - \[$ts\] \"[rng::choice $methods] $p HTTP/1.1\" $st $size \"-\" \"[rng::choice $agents]\"\n"
    }
    writefile [file join $out access.log] [join $lines ""]
}

proc gen_csv {out scale} {
    rng::seed 4
    set regions {North South East West Central}
    set products {Bolt Nut Washer Hinge Bracket {Widget, large} {Widget, small} Gear Spring Clamp}
    set n [expr {max(1000, int(1000000 * $scale))}]
    set lines {"date,region,product,qty,unit_price\n"}
    for {set i 0} {$i < $n} {incr i} {
        set p [rng::choice $products]
        if {[string first , $p] >= 0} {set p \"$p\"}
        set month [rng::int 1 12]
        set day [rng::int 1 28]
        set region [rng::choice $regions]
        set qty [rng::int 1 50]
        set whole [rng::int 0 199]
        set cents [rng::int 0 99]
        lappend lines [format "2026-%02d-%02d,%s,%s,%d,%d.%02d\n" $month $day $region $p $qty $whole $cents]
    }
    writefile [file join $out sales.csv] [join $lines ""]
}

proc gen_words {out scale} {
    rng::seed 5
    set vocab {}
    for {set i 0} {$i < 5000} {incr i} {lappend vocab [word 2 10]}
    set cum [rng::cum [zipf [llength $vocab]]]
    set target [expr {int(20000000 * $scale)}]
    set ends {. , ; ! ? {}}
    set parts {}
    set size 0
    while {$size < $target} {
        set ws {}
        for {set k 0} {$k < 12} {incr k} {lappend ws [lindex $vocab [rng::pick $cum]]}
        if {[rng::real] < 0.2} {lset ws 0 [cap [lindex $ws 0]]}
        set s "[join $ws " "][rng::choice $ends]\n"
        lappend parts $s
        incr size [string length $s]
    }
    writefile [file join $out words.txt] [join $parts ""]
}

proc gen_sort {out scale} {
    rng::seed 6
    set n [expr {max(1000, int(1000000 * $scale))}]
    set ints {}
    for {set i 0} {$i < $n} {incr i} {lappend ints [rng::int 0 2147483647]}
    writefile [file join $out ints.txt] "[join $ints \n]\n"
    set strs {}
    for {set i 0} {$i < $n} {incr i} {lappend strs [word 8 16]}
    writefile [file join $out strs.txt] "[join $strs \n]\n"
}

if {$argc < 1 || $argc > 2} {
    puts stderr "usage: gen.tcl OUT_DIR ?SCALE?"
    exit 2
}
set out [lindex $argv 0]
set scale [expr {$argc > 1 ? [lindex $argv 1] : 1.0}]
file mkdir $out
foreach g {gen_bytes gen_json gen_log gen_csv gen_words gen_sort} {$g $out $scale}
