# dict get on an owned dict and on a text dict, in a hot loop (#2560)
proc owned {n} {
    set d [dict create a 1 b 2 c 3]
    dict set d k 0
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        set k [expr {$i % 2 ? "a" : "b"}]
        incr s [dict get $d $k]
        dict incr d k
    }
    list $s [dict get $d k]
}
proc text {n} {
    set d "a 1 b 2 c 3"
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        incr s [dict get $d [expr {$i % 2 ? "a" : "c"}]]
        if {$i == 50} { set d "a 5 b 6 c 7" }
    }
    set s
}
puts [owned 200]
puts [text 200]
