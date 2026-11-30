# Sets 1,000,000 keys of one dict.
proc main {} { set d {}; for {set i 0} {$i < 1000000} {incr i} { dict set d k$i $i }; puts [dict size $d] }
main
