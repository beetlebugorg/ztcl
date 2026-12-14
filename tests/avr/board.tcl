# The board commands give the same results on the fake board of
# ztcl::avr and in the simulator.
avr::pin mode 13 out
avr::pin write 13 1
puts "13: [avr::pin read 13]"
avr::pin toggle 13
puts "13: [avr::pin read 13]"
avr::pin mode 2 pullup
avr::pin mode 3 in
puts "2: [avr::pin read 2] 3: [avr::pin read 3]"
puts "adc: [avr::adc 0]"
puts "eeprom: [avr::eeprom read 7]"
avr::eeprom write 7 300
puts "eeprom: [avr::eeprom read 7]"
puts "uart: [avr::uart read]"
avr::uart write 65
avr::uart write 10
set t [avr::millis]
avr::delay 20
puts "waited: [expr {[avr::millis] - $t >= 20}]"
