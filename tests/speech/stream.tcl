# The latency of live text: feeds sample.wav of a model folder (PCM of
# 16 bits, mono, 16 kHz) to `MODEL stream` in blocks of 20 ms at the
# speed of the audio, and prints each final text with the time from the
# end of its audio to the text, and the count of partial texts for each
# second of speech. One second of silence follows the sample.
#
#   zig-out/bin/ztcl --allow file,channels,clock,event --tclsh tests/speech/stream.tcl MODEL_DIR ?THREADS? ?WEIGHTS? ?STREAM-OPTIONS?
#
# Build the ztcl program with -Doptimize=ReleaseFast for a real number.
package require ztcl::speech
lassign $argv dir threads weights extra
if {$threads eq ""} {set threads 8}
if {$weights eq ""} {set weights file}
set m [ztcl::speech load $dir -weights $weights]
set f [open $dir/sample.wav rb]
set wav [read $f]
close $f
set at [string first data $wav]
binary scan $wav @[expr {$at + 4}]i size
binary scan $wav @[expr {$at + 8}]s[expr {$size / 2}] pcm
set samples [lmap v $pcm {expr {$v / 32768.0}}]
lappend samples {*}[lrepeat 16000 0.0]
set n [llength $samples]

proc final {d} {
    global t0
    set now [expr {([clock milliseconds] - $t0) / 1000.0}]
    set lat [expr {round(($now - [dict get $d end]) * 1000)}]
    puts [format "final %6.2f-%6.2f  %5d ms  %s" [dict get $d start] [dict get $d end] $lat [dict get $d text]]
    lappend ::lat $lat
    lappend ::text [dict get $d text]
}
proc partial {d} {
    incr ::partials
}
set lat {}
set ::text {}
set ::partials 0
set s [$m stream -language en -threads $threads -partial partial -final final {*}$extra]
set t0 [clock milliseconds]
set i 0
proc tick {} {
    global i n s samples t0
    # Feed each block that is due by the clock.
    set due [expr {([clock milliseconds] - $t0) * 16}]
    while {$i < $n && $i < $due} {
        $s feed [lrange $samples $i [expr {$i + 319}]]
        incr i 320
    }
    if {$i >= $n} {
        after 3000 {set ::done 1}
        return
    }
    after 20 tick
}
tick
vwait done
$s flush
puts "passes [dict get [$s info] passes], last pass [format %.0f [dict get [$s info] pass]] ms"
set sorted [lsort -integer $lat]
puts "latency from the end of the audio of a text: median [lindex $sorted [expr {[llength $sorted] / 2}]] ms, max [lindex $sorted end] ms"
puts "partials: $::partials, [format %.2f [expr {$::partials / (($n - 16000) / 16000.0)}]] for each second of speech"
puts "text: [join $::text]"
$s close
$m close
