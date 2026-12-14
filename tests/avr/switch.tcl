# switch and scan of the AVR subset: the same output as in Tcl.
proc name {n} {
    switch $n {
        0 { return 10 }
        1 - 2 { return 20 }
        16 { return 16 }
        default { return -1 }
    }
}
for {set i 0} {$i < 4} {incr i} { puts -nonewline "[name $i] " }
puts [name 16]
set k [scan a %c]
for {set i 0} {$i < 3} {incr i} {
    switch -- [format %c [expr {$k + $i}]] {
        a { puts alpha }
        b { puts bravo }
        default { puts other }
    }
}
set n 0
while 1 {
    incr n
    switch $n {
        5 { break }
        2 { continue }
    }
    puts -nonewline $n
}
puts ""
