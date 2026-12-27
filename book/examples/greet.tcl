proc greet {name {mark !}} {
    if {$name eq ""} {
        retrun "Hello$mark"
    }
    return "Hello, $nam$mark"
}
puts [greet]
puts [expr $argc + 1]
