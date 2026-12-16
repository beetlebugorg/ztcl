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
# The clock and the event loop on the generic timer (step 2).
set t0 [clock milliseconds]
after 50 {set done 1}
vwait done
set dt [expr {[clock milliseconds] - $t0}]
puts [expr {$dt >= 50 && $dt < 1000 ? "after 50: ok" : "after 50: $dt ms"}]
puts [clock format 86400 -gmt 1 -format %Y-%m-%d]
