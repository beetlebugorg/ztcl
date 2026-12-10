# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Inflate (RFC 1951) in Tcl, for the tools that read a gzip or zlib stream
# in a `ztcl` program with no zlib command: ztcl has none. Load it with `source`.
# It runs in ztcl and in tclsh 8.6. It is slow (about 1 MB of output in a
# second), and made for the small files of the tools.
#
#   inflate::bytes DATA                  the list of the bytes of a binary string
#   inflate::raw B POS                   a raw deflate stream at byte POS of B:
#                                        gives {DATA ENDPOS}
#   inflate::gzip B POS                  a gzip member: gives {DATA ENDPOS}
#   inflate::zlib B POS                  a zlib stream: gives {DATA ENDPOS}
#   inflate::gunzip DATA                 the data of the first gzip member
#   inflate::inflate DATA                the data of a zlib stream
#
# B is the list that `inflate::bytes` gives. ENDPOS is the byte after the
# stream, so a caller finds the next gzip member of a concatenation. The
# check values (CRC-32 and Adler-32) are skipped, not verified. An error
# is raised for a stream that is not valid.
#
# The decoder reads a code with one lookup in a table of 2^N entries, with
# N the longest code of the block.

namespace eval inflate {
    variable lbase {3 4 5 6 7 8 9 10 11 13 15 17 19 23 27 31 35 43 51 59 67 83 99 115 131 163 195 227 258}
    variable lext {0 0 0 0 0 0 0 0 1 1 1 1 2 2 2 2 3 3 3 3 4 4 4 4 5 5 5 5 0}
    variable dbase {1 2 3 4 5 7 9 13 17 25 33 49 65 97 129 193 257 385 513 769 1025 1537 2049 3073 4097 6145 8193 12289 16385 24577}
    variable dext {0 0 0 0 1 1 2 2 3 3 4 4 5 5 6 6 7 7 8 8 9 9 10 10 11 11 12 12 13 13}
    variable order {16 17 18 0 8 7 9 6 10 5 11 4 12 3 13 2 14 1 15}
}

proc inflate::bytes {data} {
    binary scan $data cu* b
    return $b
}

# The decoding table of the code lengths LENS: a list of 2^maxlen entries,
# each (length << 16) | symbol, indexed by the next maxlen bits of the
# stream (the first bit is the lowest). Gives {TABLE MAXLEN}.
proc inflate::table {lens} {
    set maxlen 0
    set count [lrepeat 16 0]
    foreach l $lens {
        if {$l > $maxlen} {set maxlen $l}
        lset count $l [expr {[lindex $count $l] + 1}]
    }
    if {$maxlen == 0} {return [list {} 0]}
    lset count 0 0
    set next [lrepeat 16 0]
    set code 0
    for {set l 1} {$l <= $maxlen} {incr l} {
        set code [expr {($code + [lindex $count [expr {$l - 1}]]) << 1}]
        lset next $l $code
    }
    set size [expr {1 << $maxlen}]
    set tab [lrepeat $size 0]
    set sym 0
    foreach l $lens {
        if {$l} {
            set c [lindex $next $l]
            lset next $l [expr {$c + 1}]
            # The code, reversed in its l bits.
            set r 0
            for {set i 0} {$i < $l} {incr i} {
                set r [expr {($r << 1) | (($c >> $i) & 1)}]
            }
            set e [expr {($l << 16) | $sym}]
            set step [expr {1 << $l}]
            for {set j $r} {$j < $size} {incr j $step} {lset tab $j $e}
        }
        incr sym
    }
    return [list $tab $maxlen]
}

proc inflate::raw {B pos} {
    variable lbase; variable lext; variable dbase; variable dext; variable order
    set out {}
    set buf 0
    set cnt 0
    set final 0
    set n [llength $B]
    while {!$final} {
        # The header of a block: 3 bits.
        while {$cnt < 3} {
            if {$pos >= $n} {error "inflate: the data ends"}
            set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
            incr pos
            incr cnt 8
        }
        set final [expr {$buf & 1}]
        set type [expr {($buf >> 1) & 3}]
        set buf [expr {$buf >> 3}]
        incr cnt -3
        if {$type == 0} {
            # A stored block: drop the bits up to the byte, then LEN and NLEN.
            set pos [expr {$pos - ($cnt >> 3)}]
            set buf 0
            set cnt 0
            set len [expr {[lindex $B $pos] | ([lindex $B $pos+1] << 8)}]
            set nlen [expr {[lindex $B $pos+2] | ([lindex $B $pos+3] << 8)}]
            if {($len ^ 0xFFFF) != $nlen} {error "inflate: bad stored block"}
            incr pos 4
            if {$pos + $len > $n} {error "inflate: the data ends"}
            lappend out {*}[lrange $B $pos [expr {$pos + $len - 1}]]
            incr pos $len
            continue
        }
        if {$type == 3} {error "inflate: bad block type"}
        if {$type == 1} {
            set ll [concat [lrepeat 144 8] [lrepeat 112 9] [lrepeat 24 7] [lrepeat 8 8]]
            lassign [table $ll] ltab lmax
            lassign [table [lrepeat 30 5]] dtab dmax
        } else {
            while {$cnt < 14} {
                set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                incr pos
                incr cnt 8
            }
            set nlen [expr {($buf & 31) + 257}]
            set ndist [expr {(($buf >> 5) & 31) + 1}]
            set ncode [expr {(($buf >> 10) & 15) + 4}]
            set buf [expr {$buf >> 14}]
            incr cnt -14
            set cl [lrepeat 19 0]
            for {set i 0} {$i < $ncode} {incr i} {
                while {$cnt < 3} {
                    set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                    incr pos
                    incr cnt 8
                }
                lset cl [lindex $order $i] [expr {$buf & 7}]
                set buf [expr {$buf >> 3}]
                incr cnt -3
            }
            lassign [table $cl] ctab cmax
            set lens {}
            set total [expr {$nlen + $ndist}]
            while {[llength $lens] < $total} {
                while {$cnt < $cmax} {
                    set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                    incr pos
                    incr cnt 8
                }
                set e [lindex $ctab [expr {$buf & ((1 << $cmax) - 1)}]]
                set l [expr {$e >> 16}]
                if {$l == 0} {error "inflate: bad code length code"}
                set sym [expr {$e & 0xFFFF}]
                set buf [expr {$buf >> $l}]
                incr cnt -$l
                if {$sym < 16} {
                    lappend lens $sym
                    continue
                }
                if {$sym == 16} {
                    if {![llength $lens]} {error "inflate: repeat with no length"}
                    set prev [lindex $lens end]
                    set nb 2; set base 3
                } elseif {$sym == 17} {
                    set prev 0
                    set nb 3; set base 3
                } else {
                    set prev 0
                    set nb 7; set base 11
                }
                while {$cnt < $nb} {
                    set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                    incr pos
                    incr cnt 8
                }
                set rep [expr {$base + ($buf & ((1 << $nb) - 1))}]
                set buf [expr {$buf >> $nb}]
                incr cnt -$nb
                for {set i 0} {$i < $rep} {incr i} {lappend lens $prev}
            }
            if {[llength $lens] != $total} {error "inflate: too many code lengths"}
            lassign [table [lrange $lens 0 [expr {$nlen - 1}]]] ltab lmax
            lassign [table [lrange $lens $nlen end]] dtab dmax
        }
        set lmask [expr {(1 << $lmax) - 1}]
        set dmask [expr {(1 << $dmax) - 1}]
        while 1 {
            while {$cnt < $lmax} {
                set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                incr pos
                incr cnt 8
            }
            set e [lindex $ltab [expr {$buf & $lmask}]]
            set l [expr {$e >> 16}]
            if {$l == 0} {error "inflate: bad literal code"}
            set sym [expr {$e & 0xFFFF}]
            set buf [expr {$buf >> $l}]
            incr cnt -$l
            if {$sym < 256} {
                lappend out $sym
                continue
            }
            if {$sym == 256} break
            set sym [expr {$sym - 257}]
            if {$sym >= 29} {error "inflate: bad length symbol"}
            set eb [lindex $lext $sym]
            while {$cnt < $eb} {
                set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                incr pos
                incr cnt 8
            }
            set len [expr {[lindex $lbase $sym] + ($buf & ((1 << $eb) - 1))}]
            set buf [expr {$buf >> $eb}]
            incr cnt -$eb
            while {$cnt < $dmax} {
                set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                incr pos
                incr cnt 8
            }
            set e [lindex $dtab [expr {$buf & $dmask}]]
            set l [expr {$e >> 16}]
            if {$l == 0} {error "inflate: bad distance code"}
            set dsym [expr {$e & 0xFFFF}]
            set buf [expr {$buf >> $l}]
            incr cnt -$l
            if {$dsym >= 30} {error "inflate: bad distance symbol"}
            set eb [lindex $dext $dsym]
            while {$cnt < $eb} {
                set buf [expr {$buf | ([lindex $B $pos] << $cnt)}]
                incr pos
                incr cnt 8
            }
            set dist [expr {[lindex $dbase $dsym] + ($buf & ((1 << $eb) - 1))}]
            set buf [expr {$buf >> $eb}]
            incr cnt -$eb
            set at [llength $out]
            if {$dist > $at} {error "inflate: the distance is too far"}
            set from [expr {$at - $dist}]
            if {$dist >= $len} {
                lappend out {*}[lrange $out $from [expr {$from + $len - 1}]]
            } else {
                for {set i 0} {$i < $len} {incr i} {lappend out [lindex $out [expr {$from + $i}]]}
            }
        }
    }
    # The bits of the last byte that the stream did not use are dropped, and
    # whole bytes that the reads took ahead go back.
    set pos [expr {$pos - ($cnt >> 3)}]
    return [list [binary format c* $out] $pos]
}

# A gzip member (RFC 1952) at byte POS of B.
proc inflate::gzip {B pos} {
    if {[lindex $B $pos] != 0x1f || [lindex $B $pos+1] != 0x8b || [lindex $B $pos+2] != 8} {
        error "inflate: not a gzip member"
    }
    set flags [lindex $B $pos+3]
    incr pos 10
    if {$flags & 4} {
        set xlen [expr {[lindex $B $pos] | ([lindex $B $pos+1] << 8)}]
        incr pos [expr {2 + $xlen}]
    }
    foreach bit {8 16} {
        if {$flags & $bit} {
            while {[lindex $B $pos] != 0} {incr pos}
            incr pos
        }
    }
    if {$flags & 2} {incr pos 2}
    lassign [raw $B $pos] data pos
    return [list $data [expr {$pos + 8}]]
}

# A zlib stream (RFC 1950) at byte POS of B.
proc inflate::zlib {B pos} {
    set cmf [lindex $B $pos]
    set flg [lindex $B $pos+1]
    if {($cmf & 15) != 8 || (($cmf << 8) | $flg) % 31 != 0} {error "inflate: not a zlib stream"}
    if {$flg & 32} {error "inflate: a preset dictionary"}
    lassign [raw $B [expr {$pos + 2}]] data pos
    return [list $data [expr {$pos + 4}]]
}

proc inflate::gunzip {data} {
    lindex [gzip [bytes $data] 0] 0
}

proc inflate::inflate {data} {
    lindex [zlib [bytes $data] 0] 0
}
