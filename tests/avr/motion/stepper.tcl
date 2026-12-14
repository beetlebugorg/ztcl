# A stepper: a move, a new target in the middle, a move back, and zero.
namespace import ztcl::board::*

stepper y -axis y -speed 4000 -accel 20000 -idle-off 100
y moveto 400
after 50
y moveto 150
while {[y busy]} {}
puts "at [y position] [y target]"
y move -75
while {[y busy]} {}
puts "at [y position]"
y zero
puts "zero [y position] [y busy]"
