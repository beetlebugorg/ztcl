# foobar: the start of the program. The logic is in lib/foobar.tcl.
source [file join [file dirname [info script]] lib foobar.tcl]
puts [foobar::greet [expr {[llength $argv] ? [lindex $argv 0] : "world"}]]
