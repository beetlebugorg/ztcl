# The live text of spoken sentences with known text (ztcl#2012):
#
#   zig-out/bin/ztcl --allow file,channels,clock,event --tclsh tests/speech/stream.tcl MODEL_DIR WAV_DIR ?THREADS? ?WEIGHTS? ?STEP? ?SILENCE? ?ROUNDS?
#
# WAV_DIR has a NAME.wav (16 kHz, mono, 16 bits, a header of 44 bytes) and a
# NAME.txt with its words for each sentence. A computer voice can make them:
# `espeak-ng -w`, or `say -o` on a Mac. Each sentence gets 0.5 s of silence
# before it and 2.5 s after it, and goes into `MODEL stream` in blocks of
# 20 ms, each one when its last sample is due. It prints:
#
#   first  the time from the first sound to the first words (-partial)
#   final  the time from the last sound to the whole text (-end)
#   wrong  the wrong words of the whole texts
#
# The first and the last sound come from the file: the first and the last
# sample over 2% of the peak. So a change of the voice detector cannot move
# them. Breath after the last word makes a time shorter, also below 0.
#
# Build the ztcl program with -Doptimize=ReleaseFast for a real number.
package require ztcl::speech
lassign $argv dir wavs threads weights step silence rounds
foreach {v d} {threads 4 weights file step 600 silence 300 rounds 1} {if {[set $v] eq ""} {set $v $d}}
set m [ztcl::speech load $dir -weights $weights]
proc norm {s} {
    regsub -all {[^a-z0-9' ]} [string map {{$3 million} {three million dollars} {sea shell} seashell {sea shore} seashore o'clock oclock 15 fifteen 7 seven 4 four 3 three - { }} [string tolower $s]] {} s
    return [regexp -all -inline {\S+} $s]
}
proc edits {a b} {
    set row {}; for {set j 0} {$j <= [llength $b]} {incr j} {lappend row $j}
    set i 0
    foreach x $a {
        incr i; set diag [lindex $row 0]; set new $i; set out $i
        foreach y $b up [lrange $row 1 end] {
            if {$up eq ""} continue
            set new [expr {min($diag + ($x ne $y), min($up, $new) + 1)}]; lappend out $new; set diag $up
        }
        set row $out
    }
    return [lindex $row end]
}
proc now {} {clock microseconds}
proc load {path} {
    set f [open $path rb]; set wav [read $f]; close $f
    binary scan $wav @44s* pcm
    set peak 1; foreach v $pcm {if {abs($v) > $peak} {set peak [expr {abs($v)}]}}
    set lim [expr {$peak * 0.02}]
    set a -1; set b 0; set i 0
    foreach v $pcm {if {abs($v) > $lim} {if {$a < 0} {set a $i}; set b $i}; incr i}
    set s [lrepeat 8000 0.0]
    foreach v $pcm {lappend s [expr {$v / 32768.0}]}
    lappend s {*}[lrepeat 40000 0.0]
    return [list $s [expr {8000 + $a}] [expr {8000 + $b}]]
}
proc tick {} {
    global i n blocks t0
    # Only blocks whose last sample is due.
    set due [expr {([now] - $t0) / 20000}]
    while {$i < $n && $i < $due} {$::s feed [lindex $blocks $i]; incr i}
    if {$i >= $n} {after 100 {set ::done 1}; return}
    set late [expr {($i + 1) * 20000 - ([now] - $t0)}]
    after [expr {max(1, $late / 1000)}] tick
}
proc partial {d} {if {$::first eq "" && [dict get $d text] ne ""} {set ::first [now]}; incr ::np}
proc end {d} {lappend ::ends [now] [dict get $d text]}
set wrong 0; set all 0; set F {}; set L {}; set missing 0; set split 0; set np 0
for {set r 0} {$r < $rounds} {incr r} {foreach w [lsort [glob $wavs/*.wav]] {
    lassign [load $w] x a b
    set blocks {}; for {set k 0} {$k < [llength $x]} {incr k 320} {lappend blocks [lrange $x $k [expr {$k + 319}]]}
    set n [llength $blocks]; set i 0; set first {}; set ends {}
    set f [open [file rootname $w].txt]; set ref [norm [read $f]]; close $f
    set s [$m stream -language en -threads $threads -step $step -silence $silence -partial partial -end end]
    set t0 [now]; after 1 tick; vwait done; $s flush; $s close
    set text {}; foreach {t x} $ends {lappend text $x}; set text [join $text]
    set e [edits $ref [norm $text]]
    incr wrong $e; incr all [llength $ref]
    if {$ends eq ""} {incr missing; continue}
    if {[llength $ends] > 2} {incr split}
    set last [expr {([lindex $ends end-1] - $t0) / 1000 - $b / 16}]
    if {$first eq ""} {set first [lindex $ends 0]}
    set fst [expr {($first - $t0) / 1000 - $a / 16}]
    lappend F $fst; lappend L $last
    puts [format "%s first %5d final %5d ms wrong %d  %s" [file tail $w] $fst $last $e $text]
}}
proc q {l p} {lindex [lsort -integer $l] [expr {int(([llength $l] - 1) * $p + 0.5)}]}
puts [format "threads %d %s step %d silence %d: first words median %d p90 %d | final median %d p90 %d max %d ms | wrong %d of %d words | missing %d, in parts %d, partials %d" \
    $threads $weights $step $silence [q $F 0.5] [q $F 0.9] [q $L 0.5] [q $L 0.9] [q $L 1] $wrong $all $missing $split $np]
$m close
