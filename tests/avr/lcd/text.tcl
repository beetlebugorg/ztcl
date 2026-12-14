# The display of the CR-10 V3: puts lcd, lcd goto, and clear.

namespace import ztcl::board::*
lcd clear
puts lcd "hello from ztcl"
puts -nonewline lcd "count "
puts lcd [expr {6 * 7}]
lcd goto 3 5
puts -nonewline lcd "odd"
lcd goto 2 0
for {set i 0} {$i < 20} {incr i} { puts -nonewline lcd [expr {$i % 10}] }
puts "on the serial port"
