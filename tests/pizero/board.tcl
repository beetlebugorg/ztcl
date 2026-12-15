# The board commands give the same results on the fake board of
# ztcl::pi and in the simulator.
namespace import ztcl::board::*
pin mode 17 out
pin write 17 1
puts "17: [pin read 17]"
pin toggle 17
puts "17: [pin read 17]"
pin mode 4 pullup
pin mode 5 in
puts "4: [pin read 4] 5: [pin read 5] 14: [pin read 14]"
puts "uart: [uart read]"
uart write 65
uart write 10
set t [clock milliseconds]
after 20
puts "waited: [expr {[clock milliseconds] - $t >= 20}]"
