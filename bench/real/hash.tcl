# SHA-256 in pure Tcl, as tcllib's sha2 is without its C code, over 2,000
# generated messages of up to 600 bytes, and a URI parser over 20,000
# generated URIs. Prints the digests of a few messages, a checksum of
# the others, and counts of the URI parts.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set K {
    0x428a2f98 0x71374491 0xb5c0fbcf 0xe9b5dba5 0x3956c25b 0x59f111f1 0x923f82a4 0xab1c5ed5
    0xd807aa98 0x12835b01 0x243185be 0x550c7dc3 0x72be5d74 0x80deb1fe 0x9bdc06a7 0xc19bf174
    0xe49b69c1 0xefbe4786 0x0fc19dc6 0x240ca1cc 0x2de92c6f 0x4a7484aa 0x5cb0a9dc 0x76f988da
    0x983e5152 0xa831c66d 0xb00327c8 0xbf597fc7 0xc6e00bf3 0xd5a79147 0x06ca6351 0x14292967
    0x27b70a85 0x2e1b2138 0x4d2c6dfc 0x53380d13 0x650a7354 0x766a0abb 0x81c2c92e 0x92722c85
    0xa2bfe8a1 0xa81a664b 0xc24b8b70 0xc76c51a3 0xd192e819 0xd6990624 0xf40e3585 0x106aa070
    0x19a4c116 0x1e376c08 0x2748774c 0x34b0bcb5 0x391c0cb3 0x4ed8aa4a 0x5b9cca4f 0x682e6ff3
    0x748f82ee 0x78a5636f 0x84c87814 0x8cc70208 0x90befffa 0xa4506ceb 0xbef9a3f7 0xc67178f2
}

proc sha256 {data} {
    global K
    set h {0x6a09e667 0xbb67ae85 0x3c6ef372 0xa54ff53a 0x510e527f 0x9b05688c 0x1f83d9ab 0x5be0cd19}
    set len [string length $data]
    append data \x80 [string repeat \0 [expr {(55 - $len) % 64}]]
    append data [binary format W [expr {$len * 8}]]
    set n [string length $data]
    for {set off 0} {$off < $n} {incr off 64} {
        binary scan $data @${off}Iu16 w
        for {set t 16} {$t < 64} {incr t} {
            set x [lindex $w [expr {$t - 15}]]
            set y [lindex $w [expr {$t - 2}]]
            set s0 [expr {((($x >> 7) | ($x << 25)) ^ (($x >> 18) | ($x << 14)) ^ ($x >> 3)) & 0xffffffff}]
            set s1 [expr {((($y >> 17) | ($y << 15)) ^ (($y >> 19) | ($y << 13)) ^ ($y >> 10)) & 0xffffffff}]
            lappend w [expr {([lindex $w [expr {$t - 16}]] + $s0 + [lindex $w [expr {$t - 7}]] + $s1) & 0xffffffff}]
        }
        lassign $h a b c d e f g hh
        for {set t 0} {$t < 64} {incr t} {
            set S1 [expr {((($e >> 6) | ($e << 26)) ^ (($e >> 11) | ($e << 21)) ^ (($e >> 25) | ($e << 7))) & 0xffffffff}]
            set ch [expr {($e & $f) ^ (~$e & $g)}]
            set t1 [expr {($hh + $S1 + $ch + [lindex $K $t] + [lindex $w $t]) & 0xffffffff}]
            set S0 [expr {((($a >> 2) | ($a << 30)) ^ (($a >> 13) | ($a << 19)) ^ (($a >> 22) | ($a << 10))) & 0xffffffff}]
            set mj [expr {($a & $b) ^ ($a & $c) ^ ($b & $c)}]
            set t2 [expr {($S0 + $mj) & 0xffffffff}]
            set hh $g; set g $f; set f $e
            set e [expr {($d + $t1) & 0xffffffff}]
            set d $c; set c $b; set b $a
            set a [expr {($t1 + $t2) & 0xffffffff}]
        }
        set i 0
        foreach v [list $a $b $c $d $e $f $g $hh] {
            lset h $i [expr {([lindex $h $i] + $v) & 0xffffffff}]
            incr i
        }
    }
    set out ""
    foreach v $h { append out [format %08x $v] }
    return $out
}

# The parts of a URI as a dict, as RFC 3986 appendix B splits it, with
# the query as a dict of decoded pairs.
proc parseUri {uri} {
    regexp {^(?:([^:/?#]+):)?(?://([^/?#]*))?([^?#]*)(?:\?([^#]*))?(?:#(.*))?$} $uri -> scheme auth path query frag
    set user ""; set port ""
    set host $auth
    regexp {^(?:([^@]*)@)?([^:]*)(?::([0-9]+))?$} $auth -> user host port
    set q {}
    foreach pair [split $query &] {
        if {$pair eq ""} continue
        lassign [split $pair =] k v
        dict lappend q [decode $k] [decode $v]
    }
    dict create scheme [string tolower $scheme] user $user host [string tolower $host] port $port path $path query $q fragment $frag
}
proc decode {s} {
    set s [string map {+ " "} $s]
    while {[regexp -indices {%([0-9A-Fa-f]{2})} $s m]} {
        set c [format %c [scan [string range $s [expr {[lindex $m 0] + 1}] [lindex $m 1]] %x]]
        set s [string replace $s [lindex $m 0] [lindex $m 1] $c]
    }
    return $s
}

set seed 7
proc rnd {n} {
    global seed
    set seed [expr {($seed * 1103515245 + 12345) % 2147483648}]
    return [expr {($seed >> 16) % $n}]
}

foreach m {"" abc "The quick brown fox jumps over the lazy dog"} { puts "sha256([list $m]) = [sha256 $m]" }
set sum 0
for {set k 0} {$k < 2000} {incr k} {
    set msg ""
    set n [rnd 600]
    for {set i 0} {$i < $n} {incr i} { append msg [format %c [expr {32 + [rnd 95]}]] }
    set d [sha256 $msg]
    scan [string range $d 0 7] %llx top
    set sum [expr {($sum * 31 + $top) % 1000000007}]
}
puts "digest checksum $sum"

set schemes {http https ftp HTTP}
set hosts {example.org Example.COM tcl.tk 127.0.0.1 localhost}
set counts {}
for {set k 0} {$k < 20000} {incr k} {
    set uri "[lindex $schemes [rnd 4]]://"
    if {[rnd 4] == 0} { append uri "user[rnd 10]@" }
    append uri [lindex $hosts [rnd 5]]
    if {[rnd 3] == 0} { append uri ":[expr {8000 + [rnd 100]}]" }
    for {set i 0} {$i < [rnd 4]} {incr i} { append uri "/p[rnd 50]" }
    if {[rnd 2]} { append uri "?q=a%20b+c&n=[rnd 100]&q=%41%42" }
    if {[rnd 5] == 0} { append uri "#frag[rnd 9]" }
    set p [parseUri $uri]
    dict incr counts host:[dict get $p host]
    dict incr counts scheme:[dict get $p scheme]
    if {[dict get $p port] ne ""} { dict incr counts port }
    if {[dict exists $p query q]} { dict incr counts [dict get $p query q] }
}
foreach k [lsort [dict keys $counts]] { puts "$k [dict get $counts $k]" }
