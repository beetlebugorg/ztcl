# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fake board of ztcl::avr (src/avr/cmd.zig): the commands of the AVR
# subset in the namespace avr, so a script of the subset runs in ztcl.
# The board is mega2560 until `ztcl::avr::fake board NAME`.

namespace eval ::ztcl::avr::fake {
    variable board mega2560
    variable info {}
    variable now 0
    variable input {}
    variable mode
    variable level
    variable drive
    variable adc
    variable eeprom
    array set mode {}
    array set level {}
    array set drive {}
    array set adc {}
    array set eeprom {}

    proc reset {} {
        variable now 0
        variable input {}
        variable lcd [lrepeat 4 [string repeat " " 16]]
        variable lcd_row 0
        variable lcd_col 0
        # The frame of the graphics, a string of 128 bits for each row;
        # what lcd show sent, empty before the first show.
        variable frame [lrepeat 64 [string repeat 0 128]]
        # The steppers and the encoders: name -> dict of the state.
        variable steppers [dict create]
        variable encoders [dict create]
        variable shown {}
        # The duty of each pin that pwm set: pin -> 0 to 255.
        variable duty [dict create]
        foreach v {mode level drive adc eeprom} {
            variable $v
            ::array unset $v
            ::array set $v {}
        }
        variable board
        variable info [::ztcl::avr::board $board]
        return
    }

    proc board {{name ""}} {
        variable board
        if {$name ne ""} {
            ::ztcl::avr::board $name
            set board $name
            reset
        }
        return $board
    }

    # The text that ztcl::board::uart read gives, one byte at a time.
    proc input {text} {
        variable input
        append input $text
        return
    }

    # Drives a pin from outside: 0, 1, or "" to stop.
    proc drive {pin value} {
        variable drive
        if {$value eq ""} {
            unset -nocomplain drive($pin)
        } else {
            set drive($pin) [expr {$value ? 1 : 0}]
        }
        return
    }

    proc setAdc {channel value} {
        variable adc
        set adc($channel) $value
        return
    }

    # The level of each pin that the script made an output.
    proc outputs {} {
        variable mode
        variable level
        set out {}
        foreach pin [lsort -integer [::array names mode]] {
            if {$mode($pin) eq "out"} {
                lappend out $pin [expr {[info exists level($pin)] ? $level($pin) : 0}]
            }
        }
        return $out
    }

    proc checkPin {pin {write 0}} {
        variable info
        if {![string is integer -strict $pin] || $pin < 0 || $pin >= [dict get $info pins]} {
            error "no such pin: $pin"
        }
        if {$write && [dict exists [dict get $info reserved] $pin]} {
            error "the pin is reserved on this board: pin $pin is [dict get $info reserved $pin]"
        }
    }

    # The 4 text lines of the display, with no spaces at the end.
    proc lcdLines {} {
        variable lcd
        lmap l $lcd {string trimright $l}
    }

    # A character on the display at the place, as the ST7920 does: a
    # character past column 15 is dropped, and a newline goes to the
    # start of the next row.
    proc lcdPut {text} {
        variable lcd
        variable lcd_row
        variable lcd_col
        foreach c [split $text ""] {
            if {$c eq "\n"} {
                set lcd_row [expr {($lcd_row + 1) % 4}]
                set lcd_col 0
                lcdGoto $lcd_row 0
            } elseif {$lcd_col < 16} {
                lset lcd $lcd_row [string replace [lindex $lcd $lcd_row] $lcd_col $lcd_col $c]
                incr lcd_col
            }
        }
    }

    proc lcdGoto {row col} {
        variable lcd_row $row
        variable lcd_col $col
        # The ST7920 addresses 2 characters: an odd column writes a space
        # before it.
        if {$col % 2} {
            variable lcd
            lset lcd $row [string replace [lindex $lcd $row] $col-1 $col-1 " "]
        }
    }

    # The pixels that lcd show sent: 32 hex digits for each of the 64
    # rows, or an empty list before the first show.
    proc pixels {} {
        variable shown
        lmap row $shown {binary encode hex [binary format B128 $row]}
    }

    # The motion runs at 20000 ticks a second, as Timer1 on the chip,
    # with the same integer steps (motion.zig).
    variable rate 20000

    proc advance {ms} {
        variable steppers
        variable rate
        if {![dict size $steppers]} return
        set ticks [expr {$ms * $rate / 1000}]
        dict for {name s} $steppers {
            dict with s {
                for {set t 0} {$t < $ticks} {incr t} {
                    if {$v == 0} {
                        if {$target == $pos} {
                            if {$idle_ticks && $idle < $idle_ticks} {
                                incr idle
                                if {$idle == $idle_ticks} {set on 0}
                            }
                            continue
                        }
                        set way [expr {$target < $pos ? -1 : 1}]
                        set on 1
                    }
                    set d [expr {($target - $pos) * $way}]
                    if {$d > 0 && $stop < $d} {
                        set mode 1
                        incr v $accel
                        if {$v >= $vmax} {set v $vmax; set mode 0}
                    } else {
                        set mode 2
                        incr v [expr {-$accel}]
                        if {$v <= 0} {set v 0; set acc 0; set stop 0; continue}
                    }
                    incr acc $v
                    if {$acc >= (1 << 24)} {
                        set acc [expr {$acc & 0xffffff}]
                        incr pos $way
                        incr steps
                        set idle 0
                        if {$mode == 1} {incr stop} elseif {$mode == 2 && $stop > 0} {incr stop -1}
                        if {$pos == $target && $stop < 2} {set v 0; set acc 0; set stop 0}
                    }
                }
            }
            dict set steppers $name $s
        }
    }

    # The steppers: name {position N steps N on 0|1}, for a test.
    proc steppers {} {
        variable steppers
        set out {}
        dict for {name s} $steppers {
            dict set out $name [list position [dict get $s pos] steps [dict get $s steps] on [dict get $s on]]
        }
        return $out
    }

    # Turns the knob of an encoder by CLICKS, or presses its button.
    proc turn {name clicks} {
        variable encoders
        dict set encoders $name count [expr {[dict get $encoders $name count] + [dict get $encoders $name per] * $clicks}]
    }

    proc press {name} {
        variable encoders
        dict set encoders $name pressed 1
    }

    proc pixel {x y on} {
        variable frame
        lset frame $y [string replace [lindex $frame $y] $x $x [expr {$on ? 1 : 0}]]
    }

    # The glyphs of the small font, from the art of font5x7.txt: the code
    # of a character to its rows.
    variable glyphs [dict create]
    foreach line [split $fontArt \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        dict set glyphs [lindex $line 0] [lrange $line 1 end]
    }

    # Draws STR in the frame at X, Y, as the program draws it: each pixel
    # of a glyph a square of SCALE, a column of space after each glyph,
    # and no glyph that starts past the right edge.
    proc text {x y str scale} {
        variable glyphs
        foreach ch [split $str ""] {
            if {$x > 127} break
            scan $ch %c code
            if {![dict exists $glyphs $code]} {set code 63}
            set rows [dict get $glyphs $code]
            set w [string length [lindex $rows 0]]
            for {set c 0} {$c < $w} {incr c} {
                for {set r 0} {$r < 7} {incr r} {
                    if {[string index [lindex $rows $r] $c] ne "#"} continue
                    for {set dy 0} {$dy < $scale} {incr dy} {
                        for {set dx 0} {$dx < $scale} {incr dx} {
                            set px [expr {$x + $c * $scale + $dx}]
                            set py [expr {$y + $r * $scale + $dy}]
                            if {$px < 128 && $py < 64} {pixel $px $py 1}
                        }
                    }
                }
            }
            incr x [expr {($w + 1) * $scale}]
        }
    }

    proc xy {x y} {
        if {![string is entier -strict $x] || ![string is entier -strict $y]} {
            error "expected integer but got \"$x $y\""
        }
        if {$x < 0 || $x > 127 || $y < 0 || $y > 63} {
            error "no such pixel on the display: x 0 to 127, y 0 to 63"
        }
    }

    namespace export reset board input drive setAdc outputs lcdLines pixels steppers turn press
    namespace ensemble create -map {
        reset reset board board input input drive drive adc setAdc outputs outputs lcd lcdLines pixels pixels steppers steppers turn turn press press
    }
    reset
}

# The commands of the board, for namespace import ztcl::board::*. The
# fixed array keeps its full name: a short array is the array of Tcl.
namespace eval ::ztcl::board {
    namespace export claim pin pwm adc uart eeprom lcd stepper encoder
}

proc ::ztcl::board::array {name size {type int}} {
    if {$type ni {int double}} {error "the type of an array is int or double"}
    upvar #0 $name a
    set zero [expr {$type eq "int" ? 0 : 0.0}]
    for {set i 0} {$i < $size} {incr i} {set a($i) $zero}
    return
}

# The display of the board: ztcl::board::lcd clear, ztcl::board::lcd goto ROW COL, and
# puts lcd TEXT.
proc ::ztcl::avr::fake::lcdCheck {} {
    variable info
    if {"lcd" ni [dict values [dict get $info groups]]} {
        error "[dict get $info name] has no display: ztcl::board::lcd and puts lcd need a board with one, such as cr10v3"
    }
}

proc ::ztcl::board::lcd {sub args} {
    ::ztcl::avr::fake::lcdCheck
    switch -- $sub {
        clear {
            if {[llength $args]} {error "usage: ztcl::board::lcd clear"}
            set ::ztcl::avr::fake::lcd [lrepeat 4 [string repeat " " 16]]
            ::ztcl::avr::fake::lcdGoto 0 0
        }
        goto {
            if {[llength $args] != 2} {error "usage: ztcl::board::lcd goto ROW COL"}
            lassign $args row col
            if {$row < 0 || $row > 3 || $col < 0 || $col > 15} {
                error "no such place on the display: row 0 to 3, column 0 to 15"
            }
            ::ztcl::avr::fake::lcdGoto $row $col
        }
        text {
            set usage "usage: ztcl::board::lcd text X Y STRING ?-font small|big?"
            if {[llength $args] != 3 && [llength $args] != 5} {error $usage}
            lassign $args x y str opt font
            set scale 1
            if {[llength $args] == 5} {
                if {$opt ne "-font"} {error $usage}
                switch -- $font {
                    small {set scale 1}
                    big {set scale 2}
                    default {error "no font \"$font\": the fonts are small and big"}
                }
            }
            ::ztcl::avr::fake::xy $x $y
            ::ztcl::avr::fake::text $x $y $str $scale
        }
        rect - circle - arc - invert {
            set forms {rect {4 X Y W H ?-fill?} circle {3 X Y R ?-fill?} arc {5 X Y R START EXTENT} invert {4 X Y W H}}
            lassign [dict get $forms $sub] n
            set usage "usage: ztcl::board::lcd $sub [lrange [dict get $forms $sub] 1 end]"
            set proc lcd:$sub
            if {[llength $args] == $n + 1 && [lindex $args end] eq "-fill" && $sub in {rect circle}} {
                set proc lcd:${sub}fill
                set args [lrange $args 0 end-1]
            }
            if {[llength $args] != $n} {error $usage}
            foreach a $args {
                if {![string is entier -strict $a]} {error "expected integer but got \"$a\""}
            }
            ::ztcl::avr::fake::lib::$proc {*}$args
        }
        pixel {
            if {[llength $args] != 3} {error "usage: ztcl::board::lcd pixel X Y ON"}
            lassign $args x y on
            ::ztcl::avr::fake::xy $x $y
            ::ztcl::avr::fake::pixel $x $y $on
        }
        line {
            if {[llength $args] != 5} {error "usage: ztcl::board::lcd line X0 Y0 X1 Y1 ON"}
            lassign $args x0 y0 x1 y1 on
            ::ztcl::avr::fake::xy $x0 $y0
            ::ztcl::avr::fake::xy $x1 $y1
            # The line of Bresenham, as the chip draws it.
            set dx [expr {abs($x1 - $x0)}]
            set sx [expr {$x0 < $x1 ? 1 : -1}]
            set dy [expr {-abs($y1 - $y0)}]
            set sy [expr {$y0 < $y1 ? 1 : -1}]
            set err [expr {$dx + $dy}]
            while 1 {
                ::ztcl::avr::fake::pixel $x0 $y0 $on
                if {$x0 == $x1 && $y0 == $y1} break
                set e2 [expr {2 * $err}]
                if {$e2 >= $dy} {incr err $dy; incr x0 $sx}
                if {$e2 <= $dx} {incr err $dx; incr y0 $sy}
            }
        }
        fill {
            if {[llength $args] != 1} {error "usage: ztcl::board::lcd fill ON"}
            set ::ztcl::avr::fake::frame [lrepeat 64 [string repeat [expr {[lindex $args 0] ? 1 : 0}] 128]]
        }
        show {
            if {[llength $args]} {error "usage: ztcl::board::lcd show"}
            set ::ztcl::avr::fake::shown $::ztcl::avr::fake::frame
            # The graphics RAM and the text share the address of the
            # chip: the text place goes to row 0, column 0.
            ::ztcl::avr::fake::lcdGoto 0 0
        }
        default {error "usage: ztcl::board::lcd clear|goto|pixel|line|fill|rect|circle|arc|invert|text|show ..."}
    }
    return
}

# puts lcd TEXT writes on the display; each other puts goes on.
if {[info commands ::ztcl::avr::fake::puts] eq ""} {
    rename ::puts ::ztcl::avr::fake::puts
    proc ::puts {args} {
        set nl [expr {[lindex $args 0] ne "-nonewline"}]
        set rest [expr {$nl ? $args : [lrange $args 1 end]}]
        if {[llength $rest] == 2 && [lindex $rest 0] eq "lcd"} {
            ::ztcl::avr::fake::lcdCheck
            ::ztcl::avr::fake::lcdPut [lindex $rest 1][expr {$nl ? "\n" : ""}]
            return
        }
        tailcall ::ztcl::avr::fake::puts {*}$args
    }
}

# Frees the reserved pins of GROUP on the board, such as stepper.
proc ::ztcl::board::claim {group} {
    upvar #0 ::ztcl::avr::fake::info info
    set reserved [dict get $info reserved]
    set found 0
    dict for {pin g} [dict get $info groups] {
        if {$g eq $group} {
            dict unset reserved $pin
            set found 1
        }
    }
    if {!$found} {error "[dict get $info name] has no pins of the group \"$group\" to claim"}
    dict set info reserved $reserved
    return
}

# The PWM of a timer pin. Duty 0 and 255 drive the pin low and high.
proc ::ztcl::board::pwm {args} {
    if {[llength $args] != 2} {error "usage: ztcl::board::pwm PIN DUTY"}
    lassign $args pin d
    ::ztcl::avr::fake::checkPin $pin 1
    set info $::ztcl::avr::fake::info
    if {$pin ni [dict get $info pwm]} {
        error "pin $pin has no PWM on [dict get $info name]; the PWM pins are: [dict get $info pwm]"
    }
    if {![string is entier -strict $d] || $d < 0 || $d > 255} {error "the duty of pwm is 0 to 255"}
    dict set ::ztcl::avr::fake::duty $pin $d
    set ::ztcl::avr::fake::mode($pin) out
    if {$d == 0 || $d == 255} {set ::ztcl::avr::fake::level($pin) [expr {$d == 255}]}
    return
}

proc ::ztcl::board::pin {sub pin args} {
    upvar #0 ::ztcl::avr::fake::mode mode ::ztcl::avr::fake::level level ::ztcl::avr::fake::drive drive
    switch -- $sub {
        mode {
            ::ztcl::avr::fake::checkPin $pin 1
            set m [lindex $args 0]
            if {[llength $args] != 1 || $m ni {in out pullup}} {error "usage: ztcl::board::pin mode PIN in|out|pullup"}
            set mode($pin) $m
            if {$m ne "out"} {set level($pin) [expr {$m eq "pullup"}]}
        }
        write {
            ::ztcl::avr::fake::checkPin $pin 1
            if {[llength $args] != 1} {error "usage: ztcl::board::pin write PIN 0|1"}
            set level($pin) [expr {[lindex $args 0] != 0}]
        }
        toggle {
            ::ztcl::avr::fake::checkPin $pin 1
            set level($pin) [expr {!([info exists level($pin)] && $level($pin))}]
        }
        read {
            ::ztcl::avr::fake::checkPin $pin
            set m [expr {[info exists mode($pin)] ? $mode($pin) : "in"}]
            if {$m eq "out"} {return [expr {[info exists level($pin)] ? $level($pin) : 0}]}
            if {[info exists drive($pin)]} {return $drive($pin)}
            return [expr {$m eq "pullup"}]
        }
        default {error "usage: ztcl::board::pin mode|write|read|toggle PIN ..."}
    }
    return
}

proc ::ztcl::board::adc {channel} {
    upvar #0 ::ztcl::avr::fake::adc adc ::ztcl::avr::fake::info info
    if {$channel < 0 || $channel >= [dict get $info analog]} {error "no such ADC channel: $channel"}
    expr {[info exists adc($channel)] ? $adc($channel) : 0}
}

# `clock milliseconds` is the clock of the fake board, from 0 at the
# start, as on the chip. Each other form of clock goes to the clock of
# the interpreter, when it has one.
if {[info commands ::ztcl::avr::fake::clock] eq ""} {
    if {[info commands ::clock] ne ""} {rename ::clock ::ztcl::avr::fake::clock}
    proc ::clock {args} {
        if {$args eq "milliseconds"} {return $::ztcl::avr::fake::now}
        if {[info commands ::ztcl::avr::fake::clock] eq ""} {
            error "clock of the fake board has only clock milliseconds: the other forms need the capability clock"
        }
        return [::ztcl::avr::fake::clock {*}$args]
    }
}

# `after MS` waits on the clock of the fake board, as on the chip. Each
# other form of after goes to the after of the interpreter, when it has
# one.
if {[info commands ::ztcl::avr::fake::after] eq ""} {
    if {[info commands ::after] ne ""} {rename ::after ::ztcl::avr::fake::after}
    proc ::after {args} {
        if {[llength $args] == 1 && [string is integer -strict [lindex $args 0]]} {
            set ms [lindex $args 0]
            if {$ms > 0} {
                incr ::ztcl::avr::fake::now $ms
                ::ztcl::avr::fake::advance $ms
            }
            return
        }
        if {[info commands ::ztcl::avr::fake::after] eq ""} {
            error "after of the fake board takes only MS: the other forms need the capability event"
        }
        return [::ztcl::avr::fake::after {*}$args]
    }
}

proc ::ztcl::board::uart {sub args} {
    switch -- $sub {
        read {
            upvar #0 ::ztcl::avr::fake::input input
            if {$input eq ""} {return -1}
            set c [string index $input 0]
            set input [string range $input 1 end]
            scan $c %c code
            return $code
        }
        write {
            puts -nonewline [format %c [expr {[lindex $args 0] & 255}]]
        }
        default {error "usage: ztcl::board::uart read|write ..."}
    }
    return
}

proc ::ztcl::board::eeprom {sub addr args} {
    upvar #0 ::ztcl::avr::fake::eeprom mem ::ztcl::avr::fake::info info
    if {$addr < 0 || $addr >= [dict get $info eeprom]} {error "EEPROM address out of range: $addr"}
    switch -- $sub {
        read {return [expr {[info exists mem($addr)] ? $mem($addr) : 255}]}
        write {set mem($addr) [expr {[lindex $args 0] & 255}]}
        default {error "usage: ztcl::board::eeprom read|write ADDR ..."}
    }
    return
}


# ztcl::board::stepper NAME ?options?: a command NAME, as on the chip.
proc ::ztcl::board::stepper {name args} {
    set usage "ztcl::board::stepper NAME ?-axis NAME? ?-step PIN -dir PIN -enable PIN? ?-invert-dir 0|1? ?-speed STEPS/S? ?-accel STEPS/S2? ?-idle-off MS?"
    if {[llength $args] % 2} {error "usage: $usage"}
    set o [dict create -speed 1000 -accel 4000 -idle-off 0]
    foreach {k v} $args {
        if {$k ni {-axis -step -dir -enable -invert-dir -speed -accel -idle-off}} {
            error "bad option \"$k\": must be -axis, -step, -dir, -enable, -invert-dir, -speed, -accel, -idle-off"
        }
        dict set o $k $v
    }
    set info [::ztcl::avr::board [::ztcl::avr::fake::board]]
    if {[dict exists $o -axis]} {
        set axes [dict get $info axes]
        if {![dict exists $axes [dict get $o -axis]]} {
            error "[dict get $info name] has no axis \"[dict get $o -axis]\"; the axes are:[expr {[dict size $axes] ? " [join [dict keys $axes]]" : " none"}]"
        }
    } elseif {![dict exists $o -step] || ![dict exists $o -dir]} {
        error "stepper $name needs -axis, or -step and -dir"
    }
    set speed [dict get $o -speed]
    set accel [dict get $o -accel]
    if {$speed < 1 || $speed > 10000} {error "-speed of $name: $speed is outside 1 to 10000"}
    if {$accel < 24 || $accel > 10000000} {error "-accel of $name: $accel is outside 24 to 10000000"}
    set rate $::ztcl::avr::fake::rate
    dict set ::ztcl::avr::fake::steppers $name [dict create \
        pos 0 target 0 v 0 acc 0 stop 0 idle 0 way 1 mode 0 on 0 steps 0 \
        vmax [expr {($speed << 24) / $rate}] \
        accel [expr {max(1, ($accel << 24) / ($rate * $rate))}] \
        idle_ticks [expr {[dict get $o -idle-off] * $rate / 1000}]]
    proc ::$name {sub args} [string map [list NAME $name] {
        ::ztcl::avr::fake::stepperCmd NAME $sub $args
    }]
    return $name
}

proc ::ztcl::avr::fake::stepperCmd {name sub argv} {
    variable steppers
    # A command of the script takes time on the chip: 1 ms here, so that
    # a loop that waits on busy ends.
    incr ::ztcl::avr::fake::now
    advance 1
    set want [dict create moveto 1 move 1 position 0 target 0 busy 0 stop 0 zero 0]
    if {![dict exists $want $sub]} {
        error "no such form of $name. The forms are:\n  $name moveto POS\n  $name move STEPS\n  $name position\n  $name target\n  $name busy\n  $name stop\n  $name zero"
    }
    if {[llength $argv] != [dict get $want $sub]} {
        error "usage: $name $sub[expr {[dict exists {moveto 1 move 1} $sub] ? [dict get {moveto " POS" move " STEPS"} $sub] : ""}]"
    }
    set s [dict get $steppers $name]
    switch -- $sub {
        moveto {dict set s target [lindex $argv 0]}
        move {dict set s target [expr {[dict get $s target] + [lindex $argv 0]}]}
        position {return [dict get $s pos]}
        target {return [dict get $s target]}
        busy {return [expr {[dict get $s v] != 0 || [dict get $s pos] != [dict get $s target]}]}
        stop {
            if {[dict get $s v] != 0} {
                dict set s target [expr {[dict get $s pos] + [dict get $s way] * [dict get $s stop]}]
            } else {
                dict set s target [dict get $s pos]
            }
        }
        zero {foreach k {pos target v acc stop} {dict set s $k 0}}
    }
    dict set steppers $name $s
    return
}

# ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN?: a knob, which
# ztcl::avr::fake turn and ztcl::avr::fake press move.
proc ::ztcl::board::encoder {name args} {
    if {[llength $args] % 2} {error "usage: ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN? ?-steps-per-detent 2|4?"}
    set per 4
    foreach {k v} $args {
        if {$k ni {-a -b -button -steps-per-detent}} {error "bad option \"$k\": must be -a, -b, -button, -steps-per-detent"}
        if {$k eq "-steps-per-detent"} {
            if {$v ni {2 4}} {error "-steps-per-detent of $name: 2 or 4"}
            set per $v
        }
    }
    if {![dict exists $args -a] || ![dict exists $args -b]} {error "encoder $name needs -a PIN and -b PIN"}
    dict set ::ztcl::avr::fake::encoders $name [dict create count 0 pressed 0 per $per]
    proc ::$name {sub args} [string map [list NAME $name] {
        ::ztcl::avr::fake::encoderCmd NAME $sub $args
    }]
    return $name
}

proc ::ztcl::avr::fake::encoderCmd {name sub argv} {
    variable encoders
    incr ::ztcl::avr::fake::now
    advance 1
    if {$sub ni {count pressed zero}} {
        error "no such form of $name. The forms are:\n  $name count\n  $name pressed\n  $name zero"
    }
    if {[llength $argv]} {error "usage: $name $sub"}
    switch -- $sub {
        count {return [expr {[dict get $encoders $name count] / [dict get $encoders $name per]}]}
        pressed {
            set p [dict get $encoders $name pressed]
            dict set encoders $name pressed 0
            return $p
        }
        zero {dict set encoders $name count 0}
    }
    return
}

# The pixels of the frame for the shapes of lcd.tcl: a pixel outside the
# display is left out, and reads as 0.
namespace eval ::ztcl::avr::fake::lib {}
proc ::ztcl::avr::fake::lib::<lcd> {sub x y {on 0}} {
    set out [expr {$x < 0 || $x > 127 || $y < 0 || $y > 63}]
    switch -- $sub {
        plot {if {!$out} {::ztcl::avr::fake::pixel $x $y $on}}
        get {
            if {$out} {return 0}
            return [string index [lindex $::ztcl::avr::fake::frame $y] $x]
        }
    }
}
