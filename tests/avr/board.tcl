# The board commands give the same results on the fake board of
# ztcl::avr and in the simulator.
ztcl::board::pin mode 13 out
ztcl::board::pin write 13 1
puts "13: [ztcl::board::pin read 13]"
ztcl::board::pin toggle 13
puts "13: [ztcl::board::pin read 13]"
ztcl::board::pin mode 2 pullup
ztcl::board::pin mode 3 in
puts "2: [ztcl::board::pin read 2] 3: [ztcl::board::pin read 3]"
puts "adc: [ztcl::board::adc 0]"
puts "eeprom: [ztcl::board::eeprom read 7]"
ztcl::board::eeprom write 7 300
puts "eeprom: [ztcl::board::eeprom read 7]"
puts "uart: [ztcl::board::uart read]"
ztcl::board::uart write 65
ztcl::board::uart write 10
set t [clock milliseconds]
after 20
puts "waited: [expr {[clock milliseconds] - $t >= 20}]"
