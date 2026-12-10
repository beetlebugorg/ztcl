# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the PSS signature of pss_padding.zig: EMSA-PSS-ENCODE of RFC 8017
# with one non-zero byte in PS, signed with the private key in PEM file
# argv[0] (openssl genrsa 2048).
#
#   ztcl --allow file,channels,exec,package --tclsh mkpss.tcl key.pem

package require ztcl::crypto

proc sha256 {data} {return [ztcl::crypto hash sha256 $data]}

proc hexint {bytes} {
    binary scan $bytes H* hex
    return [expr {"0x$hex"}]
}

proc inthex {n len} {
    set hex ""
    while {$n > 0} {
        set hex [format %08x [expr {$n & 0xffffffff}]]$hex
        set n [expr {$n >> 32}]
    }
    set hex [string repeat 0 [expr {2 * $len - [string length $hex]}]]$hex
    set hex [string range $hex end-[expr {2 * $len - 1}] end]
    return [binary decode hex $hex]
}

# The value of a field of `openssl rsa -text`: the hex lines after NAME.
proc field {text name} {
    if {![regexp "$name:\\s*\n((?:\\s+\[0-9a-f:\]+\n)+)" $text - block]} {
        error "no $name in the key"
    }
    return [expr {"0x[regsub -all {[\s:]} $block {}]"}]
}

proc powmod {b e m} {
    set r 1
    set b [expr {$b % $m}]
    while {$e > 0} {
        if {$e & 1} {set r [expr {$r * $b % $m}]}
        set e [expr {$e >> 1}]
        set b [expr {$b * $b % $m}]
    }
    return $r
}

proc mgf1 {seed len} {
    set out ""
    set c 0
    while {[string length $out] < $len} {
        append out [sha256 $seed[binary format I $c]]
        incr c
    }
    return [string range $out 0 [expr {$len - 1}]]
}

if {[llength $argv] != 1} {
    puts stderr "usage: mkpss.tcl key.pem"
    exit 2
}
set text [exec openssl rsa -in [lindex $argv 0] -noout -text 2>/dev/null]
set n [field $text modulus]
set d [field $text privateExponent]
set k 256
set emLen 256
set msg "zig std pss"
set mhash [sha256 $msg]
set salt [binary format c* [lmap i [lrepeat 32 0] {incr j; expr {$j - 1}}]]
set H [sha256 [string repeat \0 8]$mhash$salt]
set ps [string repeat \0 [expr {$emLen - 32 - 32 - 2}]]
set ps [string replace $ps 10 10 \x5a]
set db $ps\x01$salt
set mask [mgf1 $H [string length $db]]
binary scan $db c* dbl
binary scan $mask c* ml
set masked [lmap a $dbl b $ml {expr {($a ^ $b) & 0xff}}]
lset masked 0 [expr {[lindex $masked 0] & 0x7f}]
set em [binary format c* $masked]$H\xbc
set sig [powmod [hexint $em] $d $n]
puts "const n_hex = \"[binary encode hex [inthex $n $k]]\";"
puts "const sig_hex = \"[binary encode hex [inthex $sig $k]]\";"
