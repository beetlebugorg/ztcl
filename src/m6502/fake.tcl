# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fake machine of ztcl::c64 (src/m6502/cmd.zig): the commands of the
# 6502 subset, so a script of the subset runs in ztcl. `after MS` moves
# the clock of the fake machine and waits for nothing. `ztcl::board::sid`
# checks its values as the compiled code does, and keeps each register
# write as {ms reg value}: `ztcl::c64::fake sid` gives the list.
# `ztcl::board::peek` and `ztcl::board::poke` use 64 KB of memory that
# starts at 0, with no chips behind it. `ztcl::board::data` writes its
# bytes there, and `ztcl::board::raster` keeps its table and runs no
# interrupt.

namespace eval ::ztcl::c64::fake {
    variable now 0
    variable writes {}
    variable ctrl {0 0 0}
    variable volume 0
    variable mem
    array set mem {}
    variable chr
    array set chr {}
    variable far
    array set far {}

    proc reset {} {
        variable mem
        array unset mem
        variable chr
        array unset chr
        variable far
        array unset far
        variable now 0
        variable writes {}
        variable ctrl {0 0 0}
        variable volume 0
        return
    }

    proc sid {} {
        variable writes
        return $writes
    }

    proc write {reg value} {
        variable now
        variable writes
        lappend writes [list $now [expr {$reg}] $value]
    }

    proc range {v lo hi} {
        if {![string is integer -strict $v] || $v < $lo || $v > $hi} {
            error "sid value out of range"
        }
        return $v
    }

    # The mask of a list of words from `words`.
    proc mask {list words} {
        set m 0
        foreach x $list {
            set i [lsearch -exact $words $x]
            if {$i < 0} {error "bad word \"$x\": must be [join $words {, }]"}
            set m [expr {$m | (1 << $i)}]
        }
        if {$m == 0} {error "the list needs one of: [join $words {, }]"}
        return $m
    }

    namespace export reset sid
    namespace ensemble create -map {reset reset sid sid}
}

namespace eval ::ztcl::board {
    namespace export sid peek poke data raster copy fill peekw chr far farpeek farpeekw
}

# The address of peek and poke: 0 to 65535, or an int whose 16 bits are
# the address, as on the machine.
proc ::ztcl::c64::fake::addr {a} {
    if {![string is integer -strict $a]} {error "expected an int but got \"$a\""}
    if {$a > 65535} {error "the address $a is out of range: 0 to 65535"}
    return [expr {$a & 0xffff}]
}

proc ::ztcl::board::peek {addr} {
    set a [::ztcl::c64::fake::addr $addr]
    if {[info exists ::ztcl::c64::fake::mem($a)]} {return $::ztcl::c64::fake::mem($a)}
    return 0
}

# poke keeps the low 8 bits of VALUE.
proc ::ztcl::board::poke {addr value} {
    set a [::ztcl::c64::fake::addr $addr]
    if {![string is integer -strict $value]} {error "expected an int but got \"$value\""}
    set ::ztcl::c64::fake::mem($a) [expr {$value & 0xff}]
    return
}

if {[info commands ::ztcl::board::array] eq ""} {
    # A byte array keeps the low byte of each value, as the 6502 does,
    # with a trace on the writes.
    proc ::ztcl::board::array {name size {type int}} {
        if {$type ni {int byte}} {error "the type of an array on the 6502 is int or byte"}
        upvar #0 $name a
        for {set i 0} {$i < $size} {incr i} {set a($i) 0}
        if {$type eq "byte"} {
            trace add variable a write ::ztcl::board::ByteOnly
        }
        return
    }
    proc ::ztcl::board::ByteOnly {name key op} {
        upvar #0 $name a
        set a($key) [expr {$a($key) & 255}]
    }
}

# The SID: VOICE is 1 to 3, and its registers start at 7 * (VOICE - 1).
proc ::ztcl::board::sid {sub args} {
    namespace upvar ::ztcl::c64::fake ctrl ctrl volume volume
    set F ::ztcl::c64::fake
    set n [dict get {volume 1 freq 2 pulse 2 wave 2 gate 2 adsr 5 filter 4 note 3} $sub]
    if {[llength $args] != $n} {
        error "wrong # args: should be \"ztcl::board::sid $sub ...\""
    }
    if {$sub eq "volume"} {
        set volume [expr {($volume & 0xf0) | [${F}::range [lindex $args 0] 0 15]}]
        ${F}::write 0x18 $volume
        return
    }
    if {$sub eq "filter"} {
        lassign $args modes cutoff res voices
        set m [${F}::mask $modes {low band high}]
        set vs [${F}::mask $voices {1 2 3}]
        ${F}::range $cutoff 0 2047
        ${F}::range $res 0 15
        ${F}::write 0x15 [expr {$cutoff & 7}]
        ${F}::write 0x16 [expr {$cutoff >> 3}]
        ${F}::write 0x17 [expr {($res << 4) | $vs}]
        set volume [expr {($volume & 0x0f) | ($m << 4)}]
        ${F}::write 0x18 $volume
        return
    }
    set v [expr {[${F}::range [lindex $args 0] 1 3] - 1}]
    set base [expr {7 * $v}]
    switch -- $sub {
        freq {
            set hz [${F}::range [lindex $args 1] 0 32767]
            set reg [expr {($hz * 4359) >> 8}]
            if {$reg > 0xffff} {error "sid value out of range"}
            ${F}::write [expr {$base}] [expr {$reg & 0xff}]
            ${F}::write [expr {$base + 1}] [expr {$reg >> 8}]
        }
        pulse {
            set w [${F}::range [lindex $args 1] 0 4095]
            ${F}::write [expr {$base + 2}] [expr {$w & 0xff}]
            ${F}::write [expr {$base + 3}] [expr {$w >> 8}]
        }
        wave {
            set i [lsearch -exact {triangle saw pulse noise} [lindex $args 1]]
            if {$i < 0} {error "bad wave \"[lindex $args 1]\": must be triangle, saw, pulse, or noise"}
            lset ctrl $v [expr {([lindex $ctrl $v] & 0x0f) | (0x10 << $i)}]
            ${F}::write [expr {$base + 4}] [lindex $ctrl $v]
        }
        gate {
            set on [expr {[lindex $args 1] != 0}]
            lset ctrl $v [expr {([lindex $ctrl $v] & 0xfe) | $on}]
            ${F}::write [expr {$base + 4}] [lindex $ctrl $v]
        }
        note {
            lassign $args - note ms
            if {[regexp {^([a-g])(#?)([0-9])$} $note -> l sharp o]} {
                set n [expr {12 * ($o + 1) + [dict get {c 0 d 2 e 4 f 5 g 7 a 9 b 11} $l] + ($sharp ne "")}]
                set reg [expr {round(440.0 * pow(2, ($n - 69) / 12.0) * 16777216.0 / 985248.0)}]
                if {$reg > 65535} {error "bad note \"$note\": must be c0 to a#7"}
            } else {
                set hz [${F}::range $note 0 32767]
                set reg [expr {($hz * 4359) >> 8}]
                if {$reg > 0xffff} {error "sid value out of range"}
            }
            ${F}::write [expr {$base}] [expr {$reg & 0xff}]
            ${F}::write [expr {$base + 1}] [expr {$reg >> 8}]
            lset ctrl $v [expr {[lindex $ctrl $v] | 1}]
            ${F}::write [expr {$base + 4}] [lindex $ctrl $v]
            ::after $ms
            lset ctrl $v [expr {[lindex $ctrl $v] & 0xfe}]
            ${F}::write [expr {$base + 4}] [lindex $ctrl $v]
        }
        adsr {
            lassign [lrange $args 1 end] a d s r
            foreach x {a d s r} {${F}::range [set $x] 0 15}
            ${F}::write [expr {$base + 5}] [expr {($a << 4) | $d}]
            ${F}::write [expr {$base + 6}] [expr {($s << 4) | $r}]
        }
    }
    return
}

# `after MS` moves the clock of the fake machine. Each other form goes
# to the after of the interpreter, when it has one.
if {[info commands ::ztcl::c64::fake::after] eq ""} {
    if {[info commands ::after] ne ""} {rename ::after ::ztcl::c64::fake::after}
    proc ::after {args} {
        if {[llength $args] == 1 && [string is integer -strict [lindex $args 0]]} {
            set ms [lindex $args 0]
            if {$ms > 0} {incr ::ztcl::c64::fake::now $ms}
            return
        }
        if {[info commands ::ztcl::c64::fake::after] eq ""} {
            error "after of the fake machine takes only MS: the other forms need the capability event"
        }
        return [::ztcl::c64::fake::after {*}$args]
    }
}

# The bytes of a list from ADDR, as LOAD puts them in the machine.
proc ::ztcl::board::data {addr bytes} {
    set a [::ztcl::c64::fake::addr $addr]
    foreach b $bytes {
        if {![string is integer -strict $b] || $b < 0 || $b > 255} {error "\"$b\" is not a byte: 0 to 255"}
        set ::ztcl::c64::fake::mem($a) $b
        incr a
    }
    return
}

# chr ADDR BYTES: the CHR ROM of an NES cartridge. The fake machine has
# no PPU: it keeps the bytes in the array chr.
proc ::ztcl::board::chr {addr bytes} {
    set a [::ztcl::c64::fake::addr $addr]
    foreach b $bytes {
        if {![string is integer -strict $b] || $b < 0 || $b > 255} {error "\"$b\" is not a byte: 0 to 255"}
        set ::ztcl::c64::fake::chr($a) $b
        incr a
    }
    return
}

# raster on TABLE and raster off: the fake machine has no VIC-II.
proc ::ztcl::board::raster {sub args} {
    switch -- $sub {
        on {
            if {[llength $args] != 1} {error "wrong # args: should be \"ztcl::board::raster on TABLE\""}
            set ::ztcl::c64::fake::raster [::ztcl::c64::fake::addr [lindex $args 0]]
        }
        off {
            if {[llength $args] != 0} {error "wrong # args: should be \"ztcl::board::raster off\""}
            set ::ztcl::c64::fake::raster -1
            # The vector of the IRQ goes back to the KERNAL, $EA31.
            set ::ztcl::c64::fake::mem(788) 49
            set ::ztcl::c64::fake::mem(789) 234
        }
        default {error "bad option \"$sub\": must be on or off"}
    }
    return
}

# copy DST SRC COUNT copies forward, byte by byte, as the 6502 does.
proc ::ztcl::board::copy {dst src count} {
    set d [::ztcl::c64::fake::addr $dst]
    set s [::ztcl::c64::fake::addr $src]
    for {set i 0} {$i < $count} {incr i} {
        ::ztcl::board::poke [expr {($d + $i) & 0xffff}] [::ztcl::board::peek [expr {($s + $i) & 0xffff}]]
    }
    return
}

# fill DST COUNT VALUE writes the low 8 bits of VALUE.
proc ::ztcl::board::fill {dst count value} {
    set d [::ztcl::c64::fake::addr $dst]
    for {set i 0} {$i < $count} {incr i} {
        ::ztcl::board::poke [expr {($d + $i) & 0xffff}] $value
    }
    return
}

# peekw ADDR gives the int of the 2 bytes at ADDR, low byte first, with
# the sign of bit 15.
# far BANK ADDR BYTES: the bytes of a bank of the PRG ROM of a UxROM
# cartridge, in the array far, by bank and address.
proc ::ztcl::board::far {bank addr bytes} {
    set a [::ztcl::c64::fake::addr $addr]
    foreach b $bytes {
        if {![string is integer -strict $b] || $b < 0 || $b > 255} {error "\"$b\" is not a byte: 0 to 255"}
        set ::ztcl::c64::fake::far($bank,$a) $b
        incr a
    }
    return
}

proc ::ztcl::board::farpeek {bank addr} {
    set a [::ztcl::c64::fake::addr $addr]
    if {[info exists ::ztcl::c64::fake::far($bank,$a)]} { return $::ztcl::c64::fake::far($bank,$a) }
    return 0
}

proc ::ztcl::board::farpeekw {bank addr} {
    set a [::ztcl::c64::fake::addr $addr]
    set v [expr {[::ztcl::board::farpeek $bank $a] | ([::ztcl::board::farpeek $bank [expr {($a + 1) & 0xffff}]] << 8)}]
    return [expr {$v >= 32768 ? $v - 65536 : $v}]
}

proc ::ztcl::board::peekw {addr} {
    set a [::ztcl::c64::fake::addr $addr]
    set v [expr {[::ztcl::board::peek $a] | ([::ztcl::board::peek [expr {($a + 1) & 0xffff}]] << 8)}]
    return [expr {$v >= 32768 ? $v - 65536 : $v}]
}
