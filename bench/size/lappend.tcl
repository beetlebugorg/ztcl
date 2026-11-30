# Appends 1,000,000 items to one list.
proc main {} { set l {}; for {set i 0} {$i < 1000000} {incr i} { lappend l item$i }; puts [llength $l] }
main
