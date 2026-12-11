# The package tcl::idna 1.0.1: IDNA host names and Punycode (RFC 3492).
# src/tcllib.zig has this file. It follows the behavior of
# library/cookiejar/idna.tcl of Tcl 9.1 (the names, the error texts, and
# the error codes). The code is new: it follows the RFC.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::tcl::idna {
    namespace ensemble create -command puny -map {
        encode punyencode
        decode punydecode
    }
    namespace ensemble create -command ::tcl::idna -map {
        encode IDNAencode
        decode IDNAdecode
        puny puny
        version {::apply {{} {package present tcl::idna} ::}}
    }

    proc IDNAencode {hostname} {
        set parts {}
        foreach part [split $hostname "\x2E。．｡"] {
            if {[regexp {[^-A-Za-z0-9]} $part]} {
                if {[regexp {[^-A-Za-z0-9\xA1-￿]} $part ch]} {
                    scan $ch %c c
                    if {$ch < "!" || $ch > "~"} {
                        set ch [format "\\u%04x" $c]
                    }
                    throw [list IDNA INVALID_NAME_CHARACTER $ch] \
                        "bad character \"$ch\" in DNS name"
                }
                set part xn--[punyencode $part]
                if {[string length $part] > 63} {
                    throw [list IDNA OVERLONG_PART $part] \
                        "hostname part too long"
                }
            }
            lappend parts $part
        }
        return [join $parts .]
    }

    proc IDNAdecode {hostname} {
        set parts {}
        foreach part [split $hostname "\x2E。．｡"] {
            if {[string match -nocase "xn--*" $part]} {
                set part [punydecode [string range $part 4 end]]
            }
            lappend parts $part
        }
        return [join $parts .]
    }

    # RFC 3492 section 5 constants.
    const digits abcdefghijklmnopqrstuvwxyz0123456789

    # RFC 3492 section 6.1: bias adaptation.
    proc adapt {delta first count} {
        set delta [expr {$delta / ($first ? 700 : 2)}]
        incr delta [expr {$delta / $count}]
        set k 0
        while {$delta > 455} {
            set delta [expr {$delta / 35}]
            incr k 36
        }
        return [expr {$k + 36 * $delta / ($delta + 38)}]
    }

    proc punyencode {string {case ""}} {
        variable digits
        if {![string is boolean $case]} {
            return -code error "\"$case\" must be boolean"
        }
        set cps {}
        set out {}
        foreach ch [split $string ""] {
            scan $ch %c cp
            lappend cps $cp
            if {$cp < 0x80} {
                if {$case eq ""} {
                    append out $ch
                } elseif {[string is true $case]} {
                    append out [string toupper $ch]
                } else {
                    append out [string tolower $ch]
                }
            }
        }
        set basic [string length $out]
        if {$basic > 0} {
            append out -
        }
        set n 0x80
        set delta 0
        set bias 72
        set h $basic
        set total [llength $cps]
        while {$h < $total} {
            set m inf
            foreach cp $cps {
                if {$cp >= $n && $cp < $m} {
                    set m $cp
                }
            }
            if {$m - $n > (0xFFFFFFFF - $delta) / ($h + 1)} {
                throw {PUNYCODE OVERFLOW} "overflow in delta computation"
            }
            incr delta [expr {($m - $n) * ($h + 1)}]
            set n $m
            foreach cp $cps {
                if {$cp < $n} {
                    if {[incr delta] > 0xFFFFFFFF} {
                        throw {PUNYCODE OVERFLOW} \
                            "overflow in delta computation"
                    }
                } elseif {$cp == $n} {
                    set q $delta
                    for {set k 36} 1 {incr k 36} {
                        set t [expr {min(max($k - $bias, 1), 26)}]
                        if {$q < $t} break
                        append out [string index $digits \
                            [expr {$t + ($q - $t) % (36 - $t)}]]
                        set q [expr {($q - $t) / (36 - $t)}]
                    }
                    append out [string index $digits $q]
                    set bias [adapt $delta [expr {$h == $basic}] [expr {$h + 1}]]
                    set delta 0
                    incr h
                }
            }
            incr delta
            incr n
        }
        return $out
    }

    proc punydecode {string {case ""}} {
        if {![string is boolean $case]} {
            return -code error "\"$case\" must be boolean"
        }
        regexp {^(?:(.*)-)?([^-]*)$} $string -> pre post
        if {[string is true -strict $case]} {
            set pre [string toupper $pre]
        } elseif {[string is false -strict $case]} {
            set pre [string tolower $pre]
        }
        set out [split $pre ""]
        set count [llength $out]
        set n 0x80
        set i 0
        set bias 72
        set first 1
        set len [string length $post]
        set pos 0
        while {$pos < $len} {
            set old $i
            set w 1
            for {set k 36} 1 {incr k 36} {
                if {$pos >= $len} {
                    throw {PUNYCODE BAD_INPUT LENGTH} "exceeded input data"
                }
                set ch [string index $post $pos]
                incr pos
                if {[string match -nocase {[a-z]} $ch]} {
                    scan [string toupper $ch] %c digit
                    incr digit -65
                } elseif {[string match {[0-9]} $ch]} {
                    set digit [expr {$ch + 26}]
                } else {
                    throw {PUNYCODE BAD_INPUT CHAR} \
                        "bad decode character \"$ch\""
                }
                incr i [expr {$digit * $w}]
                set t [expr {min(max($k - $bias, 1), 26)}]
                if {$digit < $t} break
                set w [expr {$w * (36 - $t)}]
                if {$w > 0x7FFFFFFF} {
                    throw {PUNYCODE OVERFLOW} \
                        "excessively large integer computed in digit decode"
                }
            }
            incr count
            set bias [adapt [expr {$i - $old}] $first $count]
            set first 0
            incr n [expr {$i / $count}]
            if {$n > 0x7FFFFFFF} {
                throw {PUNYCODE OVERFLOW} \
                    "excessively large integer computed in character choice"
            } elseif {$n > 0x10FFFF} {
                if {$n >= 0xD800 && $n < 0xE000} {
                    throw {PUNYCODE NON_BMP} \
                        [format "unsupported character U+%06x" $n]
                }
                throw {PUNYCODE NON_UNICODE} "bad codepoint $n"
            }
            set i [expr {$i % $count}]
            set out [linsert $out $i [format %c $n]]
            incr i
        }
        return [join $out ""]
    }
}

package provide tcl::idna 1.0.1
