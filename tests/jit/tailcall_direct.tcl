proc a {} {catch {tailcall puts T}; puts after; return x}
proc b {} {set r [a]; puts "b got $r"}
for {set i 0} {$i < 5} {incr i} b
