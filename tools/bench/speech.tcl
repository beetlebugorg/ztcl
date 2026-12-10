# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The real-time factor of ztcl::speech: the seconds of audio for each
# second of compute, for each model folder on the command line. Each
# folder needs config.json, tokenizer.json, model.safetensors, and
# sample.wav. The weights are not in the repository (docs/dev/transcribe.md).
#
#   zig-out/bin/ztcl --allow file,channels,clock --tclsh tools/bench/speech.tcl \
#       ?-threads N? ?-runs N? ?-words 1? FOLDER ...
#
# Build with -Doptimize=ReleaseFast. Each row has the best of the runs,
# after one run to warm the page cache of the weights:
#   family  params  audio_s  load_s  best_s  RTFx  words
package require ztcl::speech

set threads 8
set runs 3
set words 0
set folders {}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        -threads { set threads [lindex $argv [incr i]] }
        -runs    { set runs [lindex $argv [incr i]] }
        -words   { set words [lindex $argv [incr i]] }
        default  { lappend folders $a }
    }
}
if {![llength $folders]} {
    puts stderr "usage: speech.tcl ?-threads N? ?-runs N? ?-words 1? FOLDER ..."
    exit 2
}

# The length of a WAV file in seconds, from its chunks fmt and data.
proc wavSeconds {path} {
    set f [open $path rb]
    set b [read $f]
    close $f
    set i 12
    set rate 0
    set align 1
    while {$i + 8 <= [string length $b]} {
        binary scan $b @${i}a4iu id size
        if {$id eq "fmt "} {
            binary scan $b @[expr {$i + 12}]iu rate
            binary scan $b @[expr {$i + 20}]su align
        } elseif {$id eq "data"} {
            return [expr {double($size / $align) / $rate}]
        }
        incr i [expr {8 + $size + ($size & 1)}]
    }
    error "$path: no data chunk"
}

puts [join {family params audio_s load_s best_s RTFx words} \t]
foreach dir $folders {
    set wav [file join $dir sample.wav]
    set secs [wavSeconds $wav]
    set t0 [clock microseconds]
    set m [ztcl::speech load $dir]
    set load [expr {([clock microseconds] - $t0) / 1e6}]
    set info [$m info]
    set w [expr {$words && [dict get $info words]}]
    $m transcribe $wav -threads $threads -words $w
    set best Inf
    for {set r 0} {$r < $runs} {incr r} {
        set t0 [clock microseconds]
        set out [$m transcribe $wav -threads $threads -words $w]
        set best [expr {min($best, ([clock microseconds] - $t0) / 1e6)}]
    }
    puts [join [list [dict get $info family] [dict get $info parameters] \
        [format %.2f $secs] [format %.2f $load] [format %.2f $best] \
        [format %.1f [expr {$secs / $best}]] [expr {$w ? [llength $out] : "-"}]] \t]
    $m close
}
