# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the charts of the comparison benchmarks from results.tsv.
#
#   ztcl --allow file,channels --tclsh bench/compare/chart.tcl ?OUT_DIR ?RESULTS??
#   ztcl --allow file,channels --tclsh bench/compare/chart.tcl --markdown ?RESULTS?
#
# It writes summary-light.svg and summary-dark.svg, and FAMILY-light.svg
# and FAMILY-dark.svg for each task family, to OUT_DIR (default:
# docs/site/bench/). With --markdown, it prints the table of
# docs/performance.md and the summary lines of the home page.
#
# The results can have more than one tclsh, as the languages tclsh8.6,
# tclsh9.0, and tclsh9.1. The line `baseline` of the results names the one
# that the summary compares with, the newest. An older results file has
# one language `tclsh`.
#
# The summary chart has one row for each task. The scale is the speed
# against the baseline tclsh, on a log axis: the time of tclsh divided by
# the time of the language, or the requests per second of the language
# divided by those of tclsh. The bar is ztcl, and a gray mark is an older
# tclsh, Python, Go, or Zig.
#
# Each family chart has one group of horizontal bars for each task, with
# one bar for each language, the fastest first. A bar is the median, and
# its value is at its end. The ztcl bar has the accent color, and the
# other bars are gray. Each scale is linear and starts at 0. When the
# largest bar is more than 5 times the next one, the scale fits the other
# bars, and the largest bar ends in a break mark with its value.

set here [file dirname [file normalize [info script]]]
set root [file dirname [file dirname $here]]

# The languages other than tclsh, in the order of the charts. langs puts
# each tclsh of the results after ztcl.
set OTHER {python Python go Go zig Zig}

set FAMILIES {
    data "Data formats"
    text "Text and strings"
    sort "Sorting"
    net "Network"
    start "Startup"
    micro "Micro benchmarks"
    awfy "Are We Fast Yet"
}

set TITLES {
    base64 "base64 encode and decode, 16 MB"
    json "JSON parse and write again, 25 MB"
    csv "CSV to a report, 1,000,000 rows"
    csv_lib "CSV to a report with the package csv, 1,000,000 rows"
    weblog "Web log, 200,000 lines: a regex, counts by status and path"
    wordfreq "Word frequency, 20 MB of text"
    strfmt "Build a string of 1,000,000 formatted lines"
    template "Render an HTML table of 100,000 rows"
    sort_int "Read and sort 1,000,000 integers"
    sort_str "Read and sort 1,000,000 strings"
    http "HTTP/1.1 server, one thread, one keep-alive connection"
    tls "20 TLS 1.3 handshakes, 1 MiB each"
    hello "Hello world: start, print, exit"
    awfy_richards "Are We Fast Yet: Richards, TclOO"
    awfy_deltablue "Are We Fast Yet: DeltaBlue, TclOO"
    awfy_json "Are We Fast Yet: Json parser, TclOO"
    awfy_havlak "Are We Fast Yet: Havlak loop finder, TclOO"
    awfy_cd "Are We Fast Yet: CD collision detector, TclOO"
    awfy_list "Are We Fast Yet: List"
    awfy_bounce "Are We Fast Yet: Bounce"
    awfy_mandelbrot "Are We Fast Yet: Mandelbrot"
    awfy_nbody "Are We Fast Yet: NBody, arrays"
    awfy_permute "Are We Fast Yet: Permute"
    awfy_queens "Are We Fast Yet: Queens"
    awfy_sieve "Are We Fast Yet: Sieve"
    awfy_storage "Are We Fast Yet: Storage"
    awfy_towers "Are We Fast Yet: Towers"
    fib "Micro: recursive fib(30)"
    nbody "Micro: n-body, 50,000 steps"
}

set THEMES {
    light {bg #f8f4ea fg #2a2721 muted #5c574d ztcl #1f3a6e bar #c3baa6}
    dark {bg #1a1915 fg #e4ddcd muted #9d9687 ztcl #a9c1ee bar #57514a}
}

set W 720
set LABEL 84
set VALUE 76
set BAR 15
set ROW 21
set HEAD 26
set GAP 18
set TOP 58

# The short names of the tasks, for the summary chart and the table.
set SHORT {
    base64 "base64, 16 MiB"
    json "JSON, 25 MB"
    csv "CSV, 1,000,000 rows"
    csv_lib "CSV, package csv"
    weblog "Web log regex"
    wordfreq "Word frequency"
    strfmt "Format 1,000,000 lines"
    template "HTML template"
    sort_int "Sort integers"
    sort_str "Sort strings"
    http "HTTP server"
    tls "20 TLS 1.3 connections"
    hello "Hello world"
    fib "Micro: fib(30)"
    nbody "Micro: n-body"
}

# The tasks that the summary lines count as real-world tasks.
set REAL {base64 json csv csv_lib weblog wordfreq strfmt template sort_int sort_str http tls}

# The marks of the other languages on the summary chart. marks adds a
# triangle for each older tclsh, up and down in turn.
set MARKS {python Python circle go Go diamond zig Zig square}

set FONT "Inter, system-ui, -apple-system, Segoe UI, Helvetica, Arial, sans-serif"

# The results: R(task,lang) is a dict of unit, med, q1, q3, n. FAMOF(task)
# is the family of a task. ENV is the dict of the comment lines. MISSING
# has the pairs {task lang} that have no program.
proc load {path} {
    global R FAMOF ENV MISSING
    array unset R
    array unset FAMOF
    set ENV {}
    set MISSING {}
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set data [read $f]
    close $f
    foreach line [split $data \n] {
        if {[string match "# missing\t*" $line]} {
            lassign [lrange [split $line \t] 1 end] task lang why
            dict set MISSING [list $task $lang] $why
        } elseif {[string match "# *" $line] && [string first \t $line] >= 0} {
            set i [string first \t $line]
            dict set ENV [string range $line 2 [expr {$i - 1}]] [string range $line [expr {$i + 1}] end]
        } elseif {$line ne "" && ![string match #* $line] && ![string match "task\t*" $line]} {
            lassign [split $line \t] task fam lang unit med q1 q3 lo hi n
            set FAMOF($task) $fam
            set R($task,$lang) [dict create unit $unit med $med q1 $q1 q3 $q3 n $n]
        }
    }
}

proc env_get {key {default ""}} {
    global ENV
    if {[dict exists $ENV $key]} {return [dict get $ENV $key]}
    return $default
}

proc has {task lang} {
    global R
    info exists R($task,$lang)
}

proc d {task lang key} {
    global R
    dict get $R($task,$lang) $key
}

# The tasks that the results have, in the order of TITLES, for a family
# or (with no family) for all.
proc task_names {{fam ""}} {
    global TITLES FAMOF
    set out {}
    foreach {k -} $TITLES {
        if {[info exists FAMOF($k)] && ($fam eq "" || $FAMOF($k) eq $fam)} {lappend out $k}
    }
    return $out
}

# The languages that have a row in the results.
proc have_langs {} {
    global R
    set out {}
    foreach k [array names R] {lappend out [lindex [split $k ,] 1]}
    return [lsort -unique $out]
}

proc intlist {s} {
    set out {}
    foreach n [regexp -all -inline {[0-9]+} $s] {lappend out [scan $n %d]}
    return $out
}

# The tclsh languages of the results, the oldest first, as a list of
# {language label}. The label has the version, such as tclsh 9.1.
proc tclshs {} {
    global ENV
    set have [have_langs]
    set out {}
    dict for {k v} $ENV {
        if {[string match tclsh* $k] && $k in $have} {
            set level [string trim [lindex [split $v ,] 0]]
            set name [string range $k 5 end]
            if {$name eq ""} {set name [join [lrange [split $level .] 0 1] .]}
            lappend out [list [intlist $level] $k "tclsh $name"]
        }
    }
    set out [lsort -command cmpnums $out]
    return [lmap t $out {lrange $t 1 2}]
}

# Orders {nums ...} items by their number lists.
proc cmpnums {a b} {
    foreach x [lindex $a 0] y [lindex $b 0] {
        if {$x eq ""} {return -1}
        if {$y eq ""} {return 1}
        if {$x < $y} {return -1}
        if {$x > $y} {return 1}
    }
    return 0
}

# Each language of the charts as {language label}, in order.
proc langs {} {
    global OTHER
    set out [list {ztcl ztcl}]
    foreach t [tclshs] {lappend out $t}
    foreach {k label} $OTHER {lappend out [list $k $label]}
    return $out
}

# The tclsh that the speeds compare with, and its label.
proc baseline {} {
    set ts [tclshs]
    set k [env_get baseline]
    if {$k eq ""} {set k [expr {[llength $ts] ? [lindex $ts end 0] : "tclsh"}]}
    set label tclsh
    foreach t $ts {if {[lindex $t 0] eq $k} {set label [lindex $t 1]}}
    return [list $k $label]
}

# The marks of the summary chart: each older tclsh, then MARKS.
proc marks {} {
    global MARKS
    set base [lindex [baseline] 0]
    set out {}
    set i 0
    foreach t [tclshs] {
        if {[lindex $t 0] ne $base} {
            lappend out [list {*}$t [lindex {triangle down} [expr {$i % 2}]]]
            incr i
        }
    }
    foreach {k label shape} $MARKS {lappend out [list $k $label $shape]}
    return $out
}

proc esc {s} {string map {& &amp; < &lt; > &gt;} $s}

proc commas {n} {
    set s $n
    while {[regsub {^(-?[0-9]+)([0-9]{3})} $s {\1,\2} s]} {}
    return $s
}

proc fmt {v} {
    if {$v >= 100} {return [commas [expr {round($v)}]]}
    if {$v >= 10} {return [format %.1f $v]}
    return [format %.2f $v]
}

proc ratio {v} {
    if {$v >= 100} {return "[expr {round($v)}]×"}
    return "[format %.1f $v]×"
}

proc median {xs} {
    set v [lsort -real $xs]
    set n [llength $v]
    if {$n % 2} {return [lindex $v [expr {$n / 2}]]}
    return [expr {([lindex $v [expr {$n / 2 - 1}]] + [lindex $v [expr {$n / 2}]]) / 2.0}]
}

proc cpu_name {} {
    set cpu [lindex [split [env_get cpu] ,] 0]
    set cpu [string map {(R) "" (TM) ""} $cpu]
    set i [string first " CPU @" $cpu]
    if {$i >= 0} {set cpu [string range $cpu 0 [expr {$i - 1}]]}
    return $cpu
}

proc run_range {names} {
    global R
    set runs {}
    foreach t $names {
        foreach k [array names R $t,*] {lappend runs [d $t [lindex [split $k ,] 1] n]}
    }
    set runs [lsort -integer -unique $runs]
    if {[llength $runs] == 1} {return [lindex $runs 0]}
    return "[lindex $runs 0] to [lindex $runs end]"
}

# One task: its title, and a bar for each language, the best first.
# Gives {lines height}.
proc group {y0 task t order} {
    global W LABEL VALUE BAR ROW HEAD GAP TITLES MISSING
    set out {}
    set data {}
    foreach o $order {if {[has $task [lindex $o 0]]} {lappend data [lindex $o 0]}}
    set unit [d $task [lindex $data 0] unit]
    set rate [expr {$unit eq "req/s"}]
    set better [expr {$rate ? "requests per second, higher is better" : "wall clock ms, lower is better"}]
    set title [expr {[dict exists $TITLES $task] ? [dict get $TITLES $task] : $task}]
    lappend out "<text x=\"0\" y=\"[expr {$y0 + 15}]\" font-size=\"15\" font-weight=\"600\" fill=\"[dict get $t fg]\">[esc $title]</text>"
    lappend out "<text x=\"$W\" y=\"[expr {$y0 + 15}]\" font-size=\"12\" text-anchor=\"end\" fill=\"[dict get $t muted]\">$better</text>"
    set pairs {}
    foreach k $data {lappend pairs [list $k [d $task $k med]]}
    set sorted [lsort -real -index 1 -[expr {$rate ? "decreasing" : "increasing"}] $pairs]
    set have [lmap p $sorted {lindex $p 0}]
    set rows $have
    foreach o $order {
        set k [lindex $o 0]
        if {![has $task $k] && [dict exists $MISSING [list $task $k]]} {lappend rows $k}
    }
    set vals [lsort -real -decreasing [lmap k $have {d $task $k med}]]
    set top [expr {[llength $vals] ? [lindex $vals 0] : 1}]
    set cut [expr {[llength $vals] > 1 && [lindex $vals 0] > 5 * [lindex $vals 1]}]
    set scale [expr {$cut ? [lindex $vals 1] * 1.25 : $top}]
    set span [expr {$W - $LABEL - 8 - $VALUE}]
    set i 0
    foreach k $rows {
        set y [expr {$y0 + $HEAD + $i * $ROW}]
        incr i
        set mine [expr {$k eq "ztcl"}]
        set name [lindex [lsearch -inline -index 0 $order $k] 1]
        set fg [expr {$mine ? [dict get $t fg] : [dict get $t muted]}]
        set weight [expr {$mine ? 600 : 400}]
        lappend out "<text x=\"$LABEL\" y=\"[expr {$y + $BAR - 3}]\" font-size=\"13\" text-anchor=\"end\" font-weight=\"$weight\" fill=\"$fg\">[esc $name]</text>"
        if {![has $task $k]} {
            lappend out "<text x=\"[expr {$LABEL + 8}]\" y=\"[expr {$y + $BAR - 3}]\" font-size=\"12\" fill=\"[dict get $t muted]\">n/a</text>"
            continue
        }
        set v [d $task $k med]
        set w [expr {max(2.0, min($v / $scale, 1.0) * $span)}]
        set color [expr {$mine ? [dict get $t ztcl] : [dict get $t bar]}]
        lappend out "<rect x=\"[expr {$LABEL + 8}]\" y=\"$y\" width=\"[format %.1f $w]\" height=\"$BAR\" fill=\"$color\"/>"
        if {$v > $scale} {
            set bx [expr {$LABEL + 8 + $w - 14}]
            lappend out "<path d=\"M[format %.1f $bx] [expr {$y + $BAR + 1}] l5 [expr {-$BAR - 2}] M[format %.1f [expr {$bx + 5}]] [expr {$y + $BAR + 1}] l5 [expr {-$BAR - 2}]\" stroke=\"[dict get $t bg]\" stroke-width=\"2.5\"/>"
        }
        set label [expr {$rate ? "[commas [expr {round($v)}]] req/s" : "[fmt $v] ms"}]
        set fg2 [expr {$mine ? [dict get $t fg] : [dict get $t muted]}]
        lappend out "<text x=\"[format %.1f [expr {$LABEL + 14 + $w}]]\" y=\"[expr {$y + $BAR - 3}]\" font-size=\"12\" font-weight=\"$weight\" fill=\"$fg2\">$label</text>"
    }
    return [list $out [expr {$HEAD + [llength $rows] * $ROW + $GAP}]]
}

proc family_svg {theme title fam} {
    global THEMES W TOP FONT TITLES MISSING
    set t [dict get $THEMES $theme]
    set order [langs]
    set names [task_names $fam]
    set rr [run_range $names]
    set body {}
    set y $TOP
    foreach task $names {
        lassign [group $y $task $t $order] part h
        lappend body {*}$part
        incr y $h
    }
    set H [expr {$y + 8}]
    set na ""
    foreach task $names {
        foreach o $order {
            if {[dict exists $MISSING [list $task [lindex $o 0]]]} {set na " n/a: no program for the task."}
        }
    }
    set labels [lmap x [tclshs] {lindex $x 1}]
    global OTHER
    set others [lmap {k l} $OTHER {set l}]
    set against "[join [concat $labels [lrange $others 0 end-1]] {, }], and [lindex $others end]"
    set out [list \
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"$W\" height=\"$H\" viewBox=\"0 0 $W $H\" font-family=\"$FONT\" role=\"img\">" \
        "<title>[esc $title]: ztcl against [esc $against]</title>" \
        "<rect width=\"$W\" height=\"$H\" fill=\"[dict get $t bg]\"/>" \
        "<text x=\"0\" y=\"20\" font-size=\"19\" font-weight=\"700\" fill=\"[dict get $t fg]\">[esc $title]</text>" \
        "<text x=\"0\" y=\"40\" font-size=\"12\" fill=\"[dict get $t muted]\">The median of $rr runs of the whole process. [esc [cpu_name]], [esc [string range [env_get date] 0 9]].$na</text>"]
    lappend out {*}$body "</svg>"
    return "[join $out \n]\n"
}

# The speed of LANG against the tclsh BASE, or "".
proc speedup {task lang base} {
    if {![has $task $lang] || ![has $task $base]} {return ""}
    if {[d $task $lang unit] eq "req/s"} {
        return [expr {[d $task $lang med] / [d $task $base med]}]
    }
    return [expr {[d $task $base med] / [d $task $lang med]}]
}

# The 1-2-5 ticks from just under LO to just over HI.
proc log_ticks {lo hi} {
    set seq {}
    for {set e [expr {int(floor(log10($lo))) - 1}]} {$e < int(ceil(log10($hi))) + 2} {incr e} {
        foreach m {1 2 5} {lappend seq [expr {$m * 10.0 ** $e}]}
    }
    set a 0
    set b 1e99
    foreach v $seq {
        if {$v <= $lo && $v > $a} {set a $v}
        if {$v >= $hi && $v < $b} {set b $v}
    }
    return [lmap v $seq {if {$v >= $a && $v <= $b} {set v} else continue}]
}

proc f1 {x} {format %.1f $x}

proc mark {shape x y r} {
    switch -- $shape {
        circle {return "<circle cx=\"[f1 $x]\" cy=\"[f1 $y]\" r=\"$r\""}
        triangle {return "<path d=\"M[f1 $x] [f1 [expr {$y - $r - 1}]]L[f1 [expr {$x + $r + 1}]] [f1 [expr {$y + $r}]]L[f1 [expr {$x - $r - 1}]] [f1 [expr {$y + $r}]]Z\""}
        down {return "<path d=\"M[f1 $x] [f1 [expr {$y + $r + 1}]]L[f1 [expr {$x + $r + 1}]] [f1 [expr {$y - $r}]]L[f1 [expr {$x - $r - 1}]] [f1 [expr {$y - $r}]]Z\""}
        diamond {return "<path d=\"M[f1 $x] [f1 [expr {$y - $r - 1}]]L[f1 [expr {$x + $r + 1}]] [f1 $y]L[f1 $x] [f1 [expr {$y + $r + 1}]]L[f1 [expr {$x - $r - 1}]] [f1 $y]Z\""}
    }
    return "<rect x=\"[f1 [expr {$x - $r}]]\" y=\"[f1 [expr {$y - $r}]]\" width=\"[expr {2 * $r}]\" height=\"[expr {2 * $r}]\""
}

# The summary chart: one row for each task, the speed against tclsh.
proc summary_svg {theme} {
    global THEMES W TOP BAR ROW FONT MISSING
    set t [dict get $THEMES $theme]
    lassign [baseline] base blabel
    set ms [marks]
    set names [task_names]
    set vals {1.0}
    foreach k $names {
        foreach l [concat ztcl [lmap m $ms {lindex $m 0}]] {
            set v [speedup $k $l $base]
            if {$v ne "" && $v != 0} {lappend vals $v}
        }
    }
    set sv [lsort -real $vals]
    set ticks [log_ticks [lindex $sv 0] [lindex $sv end]]
    set lx 170
    set rx [expr {$W - 60}]
    set lt [expr {log10([lindex $ticks 0])}]
    set ht [expr {log10([lindex $ticks end])}]
    set top [expr {$TOP + 50}]
    set bottom [expr {$top + [llength $names] * $ROW}]
    set H [expr {$bottom + 50}]
    set rr [run_range $names]
    set fg [dict get $t fg]
    set muted [dict get $t muted]
    set out [list \
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"$W\" height=\"$H\" viewBox=\"0 0 $W $H\" font-family=\"$FONT\" role=\"img\">" \
        "<title>The speed of ztcl and the other languages against [esc $blabel] on each task</title>" \
        "<rect width=\"$W\" height=\"$H\" fill=\"[dict get $t bg]\"/>" \
        "<text x=\"0\" y=\"20\" font-size=\"19\" font-weight=\"700\" fill=\"$fg\">Speed against [esc $blabel]</text>" \
        "<text x=\"0\" y=\"40\" font-size=\"12\" fill=\"$muted\">Times as fast as [esc $blabel], on a log scale. To the right is faster. The median of $rr runs. [esc [cpu_name]], [esc [string range [env_get date] 0 9]].</text>"]
    set ly [expr {$TOP + 8}]
    lappend out "<rect x=\"0\" y=\"[expr {$ly - 10}]\" width=\"22\" height=\"[expr {$BAR - 4}]\" fill=\"[dict get $t ztcl]\"/>"
    lappend out "<text x=\"28\" y=\"$ly\" font-size=\"13\" font-weight=\"600\" fill=\"$fg\">ztcl</text>"
    set x 70
    foreach m $ms {
        lassign $m lang label shape
        lappend out "[mark $shape [expr {$x + 4}] [expr {$ly - 4}] 4] fill=\"$muted\"/>"
        lappend out "<text x=\"[expr {$x + 13}]\" y=\"$ly\" font-size=\"13\" fill=\"$muted\">$label</text>"
        incr x [expr {26 + 7 * [string length $label]}]
    }
    lappend out "<line x1=\"[expr {$x + 4}]\" y1=\"[expr {$ly - 11}]\" x2=\"[expr {$x + 4}]\" y2=\"[expr {$ly + 2}]\" stroke=\"$fg\" stroke-width=\"1.5\"/>"
    lappend out "<text x=\"[expr {$x + 12}]\" y=\"$ly\" font-size=\"13\" fill=\"$muted\">[esc $blabel], 1×</text>"
    foreach v $ticks {
        set xx [expr {$lx + ($rx - $lx) * (log10($v) - $lt) / ($ht - $lt)}]
        lappend out "<line x1=\"[f1 $xx]\" y1=\"[expr {$top - 4}]\" x2=\"[f1 $xx]\" y2=\"$bottom\" stroke=\"[dict get $t bar]\" stroke-width=\"1\" stroke-opacity=\"0.6\"/>"
        lappend out "<text x=\"[f1 $xx]\" y=\"[expr {$top - 9}]\" font-size=\"11\" text-anchor=\"middle\" fill=\"$muted\">[format %g $v]×</text>"
    }
    set px1 [expr {$lx + ($rx - $lx) * (0 - $lt) / ($ht - $lt)}]
    set i 0
    foreach k $names {
        set y [expr {$top + $i * $ROW + $ROW / 2.0}]
        incr i
        set short [expr {[dict exists $::SHORT $k] ? [dict get $::SHORT $k] : $k}]
        lappend out "<text x=\"[expr {$lx - 10}]\" y=\"[f1 [expr {$y + 4}]]\" font-size=\"13\" text-anchor=\"end\" fill=\"$fg\">[esc $short]</text>"
        set r [speedup $k ztcl $base]
        if {$r eq ""} {
            set why [expr {[dict exists $MISSING [list $k $base]] || ![has $k $base] ? "tclsh n/a" : "ztcl n/a"}]
            lappend out "<text x=\"[f1 [expr {$px1 + 6}]]\" y=\"[f1 [expr {$y + 4}]]\" font-size=\"12\" fill=\"$muted\">$why</text>"
            continue
        }
        set pr [expr {$lx + ($rx - $lx) * (log10($r) - $lt) / ($ht - $lt)}]
        set x0 [expr {min($px1, $pr)}]
        set x1 [expr {max($px1, $pr)}]
        lappend out "<rect x=\"[f1 $x0]\" y=\"[f1 [expr {$y - $BAR / 2.0}]]\" width=\"[f1 [expr {max($x1 - $x0, 2)}]]\" height=\"$BAR\" fill=\"[dict get $t ztcl]\"/>"
        foreach m $ms {
            lassign $m lang label shape
            set v [speedup $k $lang $base]
            if {$v ne "" && $v != 0} {
                set pv [expr {$lx + ($rx - $lx) * (log10($v) - $lt) / ($ht - $lt)}]
                lappend out "[mark $shape $pv $y 4] fill=\"$muted\" stroke=\"[dict get $t bg]\" stroke-width=\"1.5\"/>"
            }
        }
        lappend out "<text x=\"[expr {$rx + 10}]\" y=\"[f1 [expr {$y + 4}]]\" font-size=\"12\" font-weight=\"600\" fill=\"$fg\">[ratio $r]</text>"
    }
    lappend out "<line x1=\"[f1 $px1]\" y1=\"[expr {$top - 4}]\" x2=\"[f1 $px1]\" y2=\"$bottom\" stroke=\"$fg\" stroke-width=\"1.5\"/>"
    lappend out "<text x=\"0\" y=\"[expr {$bottom + 24}]\" font-size=\"12\" fill=\"$muted\">The number at the right is ztcl against [esc $blabel]. The family charts have the times. Data: bench/compare/results.tsv.</text>"
    lappend out "</svg>"
    return "[join $out \n]\n"
}

# 1 when A is faster than B, -1 when slower, and 0 when their
# interquartile ranges overlap.
proc compare {task a b} {
    if {[d $task $a q3] >= [d $task $b q1] && [d $task $b q3] >= [d $task $a q1]} {return 0}
    set am [d $task $a med]
    set bm [d $task $b med]
    set faster [expr {[d $task $a unit] eq "req/s" ? $am > $bm : $am < $bm}]
    return [expr {$faster ? 1 : -1}]
}

# Prints the table of docs/performance.md and the summary lines.
proc markdown {} {
    global SHORT REAL
    set names [task_names]
    lassign [baseline] base blabel
    set ts [tclshs]
    set head [concat Task ztcl [lmap t $ts {lindex $t 1}] [list "ztcl vs $blabel" Python Go Zig]]
    puts "| [join $head { | }] |"
    puts "|---|[string repeat ---:| [expr {[llength $head] - 1}]]"
    foreach k $names {
        foreach key [array names ::R $k,*] {set unit [dict get $::R($key) unit]; break}
        set cell {}
        foreach l [concat ztcl [lmap t $ts {lindex $t 0}]] {lappend cell [expr {[has $k $l] ? [fmt [d $k $l med]] : "n/a"}]}
        set r [speedup $k ztcl $base]
        set name [expr {[dict exists $SHORT $k] ? [dict get $SHORT $k] : $k}]
        if {$unit eq "req/s"} {append name ", requests/s"}
        set cells [list $name [lindex $cell 0]]
        lappend cells {*}[lrange $cell 1 end]
        lappend cells [expr {$r ne "" ? "**[ratio $r]**" : "n/a"}]
        foreach l {python go zig} {lappend cells [expr {[has $k $l] ? [fmt [d $k $l med]] : "n/a"}]}
        puts "| [join $cells { | }] |"
    }
    puts ""
    set real [lmap k $REAL {if {[has $k ztcl] && $k in $names} {set k} else continue}]
    set rs {}
    foreach k $real {
        set s [speedup $k ztcl $base]
        if {$s ne "" && $s != 0} {lappend rs [list $s $k]}
    }
    lassign [count $real $base] w l e n
    set med [expr {[llength $rs] ? [median [lmap r $rs {lindex $r 0}]] : 0}]
    set srt [lsort -real -index 0 $rs]
    set lo [lindex $srt 0]
    set hi [lindex $srt end]
    puts "- **Against $blabel:** faster on $w of $n real-world tasks, [ratio $med] at the median, from [ratio [lindex $lo 0]] ([dict get $SHORT [lindex $lo 1]]) to [ratio [lindex $hi 0]] ([dict get $SHORT [lindex $hi 1]])."
    foreach m [marks] {
        lassign $m lang label -
        lassign [count $real $lang] w l e n
        set tie [expr {$e ? ", with overlap on $e" : ""}]
        puts "- **Against $label:** ztcl is faster on $w of $n and slower on $l$tie."
    }
    set rr [run_range $names]
    puts "- [lindex [split [env_get cpu] ,] 0], [string range [env_get date] 0 9], the median of $rr [expr {$rr eq "1" ? "run" : "runs"}] of each program."
}

# The count of {faster slower overlap total} of ztcl against LANG.
proc count {real lang} {
    set w 0
    set l 0
    set e 0
    set n 0
    foreach k $real {
        if {![has $k $lang]} continue
        incr n
        switch -- [compare $k ztcl $lang] {
            1 {incr w}
            -1 {incr l}
            0 {incr e}
        }
    }
    return [list $w $l $e $n]
}

proc writefile {path text} {
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    puts -nonewline $f $text
    close $f
}

if {[lindex $argv 0] eq "--markdown"} {
    load [expr {$argc > 1 ? [lindex $argv 1] : [file join $here results.tsv]}]
    markdown
    return
}
set outdir [expr {$argc > 0 ? [lindex $argv 0] : [file join $root docs site bench]}]
load [expr {$argc > 1 ? [lindex $argv 1] : [file join $here results.tsv]}]
file mkdir $outdir
foreach theme [dict keys $THEMES] {
    set path [file join $outdir summary-$theme.svg]
    writefile $path [summary_svg $theme]
    puts $path
}
foreach {fam title} $FAMILIES {
    if {![llength [task_names $fam]]} continue
    foreach theme [dict keys $THEMES] {
        set path [file join $outdir $fam-$theme.svg]
        writefile $path [family_svg $theme $title $fam]
        puts $path
    }
}
