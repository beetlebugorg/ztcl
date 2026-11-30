# Appends 312,500 lines of 32 bytes to one global string: 10 MB.
set out {}
for {set i 0} {$i < 312500} {incr i} { append out [format "%031d" $i]\n }
puts [string length $out]
