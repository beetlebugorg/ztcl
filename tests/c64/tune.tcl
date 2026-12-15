# A short tune on voice 1, and a noise effect on voice 3.
ztcl::board::array notes 4
set notes(0) 262
set notes(1) 330
set notes(2) 392
set notes(3) 523
ztcl::board::sid volume 15
ztcl::board::sid adsr 1 1 4 10 3
ztcl::board::sid wave 1 pulse
ztcl::board::sid pulse 1 1024
for {set i 0} {$i < 4} {incr i} {
    ztcl::board::sid freq 1 $notes($i)
    ztcl::board::sid gate 1 1
    after 20
    ztcl::board::sid gate 1 0
    puts "note $notes($i)"
}
ztcl::board::sid adsr 3 0 9 0 0
ztcl::board::sid wave 3 noise
ztcl::board::sid freq 3 2000
ztcl::board::sid gate 3 1
after 10
ztcl::board::sid gate 3 0
