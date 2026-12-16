# The script of the boot test of the Tcl OS (ztcl#2440):
# tools/tclos/qemu.tcl compares its output with hello.out.
puts "ztcl on bare metal"
proc fib {n} { expr {$n < 2 ? $n : [fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]} }
puts "fib 20 = [fib 20]"
set d [dict create a 1 b 2]
dict incr d b 40
puts "dict: $d"
puts [lsort -integer {5 3 11 7}]
puts [string map {bare metal} "on bare"]
puts [format %.3f [expr {sqrt(2)}]]
