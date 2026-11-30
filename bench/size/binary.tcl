# Appends 1,024 blocks of 64 KB to one byte array: 64 MB.
proc main {} {
    set chunk [binary format x65536]
    set b [binary format x0]
    for {set i 0} {$i < 1024} {incr i} { append b $chunk }
    puts [string length $b]
}
main
