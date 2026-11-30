# Appends 312,500 lines of 32 bytes to one string in a proc: 10 MB.
proc main {} {
    set out {}
    for {set i 0} {$i < 312500} {incr i} { append out [format "%07d|%-12s|%10.3f\n" $i item[expr {$i % 1000}] [expr {$i * 1.5 / 7}]] }
    puts [string length $out]
}
main
