proc a {} {catch {tailcall puts T}; puts after; return x}
proc b {} {set r [a]; puts "b got $r"}
for {set i 0} {$i < 5} {incr i} b
proc q {} {error boom}
proc p {} {tailcall q}
catch p m o
puts [dict get $o -errorinfo]
proc r {} {p}
catch r m o
puts [dict get $o -errorinfo]
proc u {} {tailcall nosuch 1}
catch u m o
puts [dict get $o -errorinfo]
