# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the examples of the debugging pages (examples/debug/) and checks
# the lines that the pages show: the report of ztcl debug --explain, the
# limit errors with --report, the probe records at a limit, the compute
# units of the slow proc and its fix, and the answers of an MCP session.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/debug-examples.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl. The examples run in the
# folder of the repository, as the pages show.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]]
cd $top
set fail 0

proc out {args} {lindex [run::go {*}$args] 1}
proc head {text} {join [lrange [split $text \n] 0 19] \n}
# has NAME OUTPUT LINE: OUTPUT has a line that equals LINE.
proc has {name output line} {
    if {$line in [split $output \n]} {
        puts "ok: $name"
    } else {
        puts "FAIL: $name: no line \"$line\" in:\n[head $output]"
        set ::fail 1
    }
}
# hasre NAME OUTPUT REGEX: OUTPUT has a line that REGEX matches whole.
# The memory counts differ between builds and changes, so a report line
# matches them as digits.
proc hasre {name output re} {
    foreach l [split $output \n] {
        if {[regexp -- "^(?:$re)\$" $l]} {
            puts "ok: $name"
            return
        }
    }
    puts "FAIL: $name: no line that matches \"$re\" in:\n[head $output]"
    set ::fail 1
}

# ---- average.tcl: docs/debug/probes.md ----
set o [out $ztcl debug --explain examples/debug/average.tcl]
has "explain: the error" $o "error: divide by zero"
has "explain: the change of n" $o "  n: 1 -> 0 (line 6 to 8)"

# ---- over-limit.tcl: docs/debug/limits.md ----
set o [out $ztcl --compute 1000000 --report examples/debug/over-limit.tcl]
has "limit: the error" $o "examples/debug/over-limit.tcl:19: compute limit reached"
has "limit: the loop" $o "    (procedure \"countWords\" line 4)"
hasre "limit: the report" $o {report compute=1000000 mem=[0-9]+ peak=[0-9]+}
set o [out $ztcl debug --compute 1000000 --last 3 -p "-proc countWords -line 6 -capture {i line}" examples/debug/over-limit.tcl]
has "limit: the probe" $o "  p2 line countWords line 6: 166665 hits, 166665 records, 0 dropped, 0 errors"
has "limit: the last record" $o "  #166664 p2 proc=countWords line=6 i=1 line="
set o [out $ztcl --compute 1000000 --report examples/debug/over-limit-fixed.tcl]
has "limit fixed: the words" $o "words: 5"
hasre "limit fixed: the report" $o {report compute=15 mem=[0-9]+ peak=[0-9]+}
set o [out $ztcl --mem 10000000 --report examples/debug/over-memory.tcl]
has "memory: the error" $o "examples/debug/over-memory.tcl:15: the script used too much memory"
hasre "memory: the report" $o {report compute=[0-9]+ mem=[0-9]+ peak=[0-9]+}
set o [out $ztcl debug --mem 10000000 --last 2 -p "-proc lookup -capture {{\[array size ::cache\]}}" examples/debug/over-memory.tcl]
# The memory limit sets the count. Each hit is a record or a drop: a
# hit whose capture runs out of memory counts in dropped. The last
# record has the item and the size of the cache of the same call.
set found 0
set n ""
foreach l [split $o \n] {
    if {[regexp {^  p2 proc lookup: ([0-9]+) hits, ([0-9]+) records, ([0-9]+) dropped,} $l - h r d]} {set found 1}
    if {[regexp {^  #[0-9]+ p2 proc=lookup words=lookup item-([0-9]+) } $l - item]} {set n $item}
}
if {$found} {
    if {$h == $r + $d} {
        puts "ok: memory: the hits are the records and the drops"
    } else {
        puts "FAIL: memory: $h hits, $r records, $d dropped"
        set fail 1
    }
    has "memory: the last record" $o "  #[expr {$r - 1}] p2 proc=lookup words=lookup item-$n \[array size ::cache\]=$n"
} else {
    has "memory: the hits of the probe" $o "  p2 proc lookup: N hits, N records, 0 dropped, 0 errors"
}

# ---- slow-proc.tcl: docs/debug/slow.md ----
foreach f {slow-proc slow-proc-fixed} {
    set o [out $ztcl --report examples/debug/$f.tcl]
    has "$f: the sum" $o "299995"
    # The memory differs between the two, and the compute units are equal.
    if {[regexp -line {^report compute=700011 } $o]} {
        puts "ok: $f: the compute units"
    } else {
        puts "FAIL: $f: the compute units"
        set fail 1
    }
}

# ---- mcp-session.jsonl: docs/debug/mcp.md ----
cd examples/debug
set o [lindex [run::go -in [run::read mcp-session.jsonl] $ztcl debug --mcp] 1]
cd $top
proc answer {id} {
    global o
    foreach l [split $o \n] {
        if {[string first "\"id\":$id," $l] >= 0} {return $l}
    }
    return ""
}
proc check_answer {name id text} {
    set a [answer $id]
    if {[string first $text $a] >= 0} {
        puts "ok: $name"
    } else {
        puts "FAIL: $name: [string range $a 0 299]"
        set ::fail 1
    }
}
check_answer "mcp: run gives the error" 2 {error: divide by zero\ncode: ARITH DIVZERO}
check_answer "mcp: run gives the locals" 2 {average {3 -3}\n    items = 3 -3\n    total = 0\n    n = 0\n    x = -3}
check_answer "mcp: the probe records" 3 {#4 p2 proc=average line=6 x=-3 n=1}
check_answer "mcp: the records with where" 4 {{\"seq\":4,\"units\":33,\"thread\":0,\"probe\":\"p2\",\"kind\":\"line\",\"proc\":\"average\",\"line\":6,\"values\":{\"x\":\"-3\",\"n\":\"1\"}}}
check_answer "mcp: eval in the last run" 5 {"text":"10"}
run::cleanup
exit $fail
