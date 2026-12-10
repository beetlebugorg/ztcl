# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The word error rate and the speed of ztcl::speech on a test set, such
# as a subset of LibriSpeech test-clean (docs/dev/speech-plan.md has the
# steps to make one). REFS has one line for each utterance: the ID, a
# space, and the text. WAVDIR has the file ID.wav of each line.
#
#   zig-out/bin/ztcl --allow file,channels,clock --tclsh tools/bench/speech-wer.tcl \
#       ?-threads N? ?-weights file|int8? ?-out FILE? MODEL REFS WAVDIR
#   zig-out/bin/ztcl --allow file,channels,clock --tclsh tools/bench/speech-wer.tcl \
#       -hyps FILE REFS
#
# The first form transcribes each file with MODEL. The second form
# scores the lines "ID TEXT" of FILE, for example the output of another
# tool. Both forms put the text in one form before the count: upper
# case, with no punctuation but the apostrophe. The word error rate is
# the edit distance of the words over the count of words of REFS.
# Build with -Doptimize=ReleaseFast for a real speed.

set threads 8
set weights file
set hyps ""
set out ""
set args {}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        -threads { set threads [lindex $argv [incr i]] }
        -weights { set weights [lindex $argv [incr i]] }
        -hyps    { set hyps [lindex $argv [incr i]] }
        -out     { set out [lindex $argv [incr i]] }
        default  { lappend args $a }
    }
}

proc usage {} {
    puts stderr "usage: speech-wer.tcl ?-threads N? ?-weights file|int8? ?-out FILE? MODEL REFS WAVDIR"
    puts stderr "       speech-wer.tcl -hyps FILE REFS"
    exit 2
}

# The lines "ID TEXT" of a file as a dict.
proc readLines {path} {
    set f [open $path r]
    set d [dict create]
    foreach line [split [read $f] \n] {
        set line [string trim $line]
        if {$line eq ""} continue
        set sp [string first " " $line]
        if {$sp < 0} {
            dict set d $line ""
        } else {
            dict set d [string range $line 0 [expr {$sp - 1}]] [string range $line [expr {$sp + 1}] end]
        }
    }
    close $f
    return $d
}

# The words of a text in the one form of the count.
proc norm {text} {
    set t [string toupper $text]
    set t [string map {’ '} $t]
    regsub -all {[^A-Z0-9' ]} $t " " t
    regsub -all {(^| )'+|'+( |$)} $t " " t
    return [regexp -all -inline {\S+} $t]
}

# The edit distance of two lists of words.
proc distance {a b} {
    set n [llength $b]
    set prev {}
    for {set j 0} {$j <= $n} {incr j} { lappend prev $j }
    set i 0
    foreach x $a {
        incr i
        set cur [list $i]
        set j 0
        foreach y $b {
            set best [expr {[lindex $prev $j] + ($x ne $y)}]
            set del [expr {[lindex $prev [expr {$j + 1}]] + 1}]
            set ins [expr {[lindex $cur $j] + 1}]
            if {$del < $best} { set best $del }
            if {$ins < $best} { set best $ins }
            lappend cur $best
            incr j
        }
        set prev $cur
    }
    return [lindex $prev end]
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

proc score {refs hypd} {
    set errs 0
    set words 0
    dict for {id ref} $refs {
        set r [norm $ref]
        set h [expr {[dict exists $hypd $id] ? [norm [dict get $hypd $id]] : {}}]
        incr errs [distance $r $h]
        incr words [llength $r]
    }
    return [list $errs $words]
}

if {$hyps ne ""} {
    if {[llength $args] != 1} usage
    lassign [score [readLines [lindex $args 0]] [readLines $hyps]] errs words
    puts [format "utterances %d  words %d  errors %d  WER %.2f%%" \
        [dict size [readLines [lindex $args 0]]] $words $errs [expr {100.0 * $errs / $words}]]
    exit 0
}

if {[llength $args] != 3} usage
lassign $args model refsPath wavdir
package require ztcl::speech
set refs [readLines $refsPath]
set t0 [clock microseconds]
set m [ztcl::speech load $model -weights $weights]
set load [expr {([clock microseconds] - $t0) / 1e6}]
set lang [expr {"en" in [dict get [$m info] languages] ? "en" : "auto"}]
set audio 0.0
set compute 0.0
set hypd [dict create]
dict for {id ref} $refs {
    set wav [file join $wavdir $id.wav]
    set audio [expr {$audio + [wavSeconds $wav]}]
    set t0 [clock microseconds]
    dict set hypd $id [$m transcribe $wav -language $lang -threads $threads]
    set compute [expr {$compute + ([clock microseconds] - $t0) / 1e6}]
}
if {$out ne ""} {
    set f [open $out w]
    dict for {id text} $hypd { puts $f "$id $text" }
    close $f
}
lassign [score $refs $hypd] errs words
set info [$m info]
puts [format "%s  params %d  weights %s  threads %d  load %.2f s  audio %.1f s  compute %.1f s  RTFx %.1f  WER %.2f%% (%d/%d)" \
    [dict get $info family] [dict get $info parameters] $weights $threads $load \
    $audio $compute [expr {$audio / $compute}] [expr {100.0 * $errs / $words}] $errs $words]
$m close
