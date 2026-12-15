# List commands on a list of 200 items (#1654): microseconds per call.
set l {}
for {set i 0} {$i < 200} {incr i} {lappend l item$i}
proc rev {l} {lreverse $l}
proc rng {l} {lrange $l 1 end-1}
proc rep {l} {lreplace $l 100 100 y}
proc ins {l} {linsert $l 100 y}
proc nop {l} {set l}
foreach p {nop rev rng rep ins} {
    set t [lindex [time {$p $l} 20000] 0]
    puts "$p [format %.2f $t]"
}
foreach p {rev rng rep ins} { puts "$p [string length [$p $l]]" }
