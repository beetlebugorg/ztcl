proc a {} {catch {tailcall puts T}; puts after; return x}
proc b {} {set r [a]; puts "b got $r"}
for {set i 0} {$i < 5} {incr i} b
proc q {} {error boom}
proc p {} {tailcall q}
catch p m o
puts [dict get $o -errorinfo]
