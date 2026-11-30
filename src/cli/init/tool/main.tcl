# {{name}}: the start of the program. The logic is in lib/{{name}}.tcl.
source [file join [file dirname [info script]] lib {{name}}.tcl]
puts [{{name}}::greet [expr {[llength $argv] ? [lindex $argv 0] : "world"}]]
