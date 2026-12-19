# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs a script on a TclOS board over Wi-Fi and prints its result
# (ztcl#2524). The script comes from stdin. The board listens on UDP port
# 5141: a piece of the script goes as "ZTKE" (id, total length, offset,
# up to 1024 bytes), and the board answers "ZTKe" with the bytes it has.
# Then "ZTKQ" (id, offset of the output) asks for the result, and the
# board answers "ZTKq" (state, total length, offset, bytes). State 2 is
# done, 3 is an error of the script, 4 is a lost or a busy question.
# A message with no answer goes again each 250 ms, 60 times at most.
#
#   ztcl --allow socket,channels,clock,event --net any --tclsh tools/pi/ask.tcl BOARD_IP < script.tcl
#   ztcl ... tools/pi/ask.tcl BOARD_IP -where ?CORE?   the last samples of a core
#
# The exit code is 1 for an error of the script or no answer.

lassign $argv ip where core
if {$ip eq ""} { puts stderr "use: ask.tcl BOARD_IP ?-where ?CORE??"; exit 2 }

set s [ztcl::socket udp]
fconfigure $s -translation binary -blocking 0 -buffering full -remote [list $ip 5141]

proc fail {msg} { puts stderr $msg; exit 1 }

# Sends MSG until an answer with MAGIC and IDENT comes (and KEY at byte
# 16, when it is given). Gives the answer.
proc talk {msg magic ident {key ""}} {
    global s
    for {set try 0} {$try < 60} {incr try} {
        puts -nonewline $s $msg
        flush $s
        set end [expr {[clock milliseconds] + 250}]
        while {[clock milliseconds] < $end} {
            set d [read $s]
            if {$d eq ""} { after 2; continue }
            if {[string range $d 0 3] ne $magic} continue
            binary scan $d @4iu id
            if {$id != $ident} continue
            if {$key ne ""} {
                binary scan $d @16iu k
                if {$k != $key} continue
            }
            return $d
        }
    }
    fail "no answer from the board"
}

if {$where eq "-where"} {
    if {$core eq ""} { set core 0 }
    set ident [expr {0xffffffff - $core}]
    set d [string range [talk [binary format a4iuiu ZTKQ $ident 0] ZTKq $ident] 20 end]
    binary scan $d wu t
    puts $t
    for {set i 8} {$i + 16 <= [string length $d]} {incr i 16} {
        binary scan $d @${i}wuwu a b
        puts [format "%llx %llx" $a $b]
    }
    exit 0
}

fconfigure stdin -translation binary
set src [read stdin]
set ident [expr {[clock microseconds] & 0x7fffffff}]
set t0 [clock milliseconds]
set off 0
while {$off < [string length $src]} {
    set piece [string range $src $off [expr {$off + 1023}]]
    set d [talk [binary format a4iuiuiu ZTKE $ident [string length $src] $off]$piece ZTKe $ident]
    binary scan $d @8iuiu got state
    if {$state == 4} {
        if {[clock milliseconds] - $t0 > 60000} { fail "another question runs" }
        after 100
        continue
    }
    set off $got
}
set out ""
while 1 {
    set d [talk [binary format a4iuiu ZTKQ $ident [string length $out]] ZTKq $ident [string length $out]]
    binary scan $d @8iuiu state total
    if {$state < 2} {
        if {[clock milliseconds] - $t0 > 180000} { fail "the script still runs after 180 s" }
        after 20
        continue
    }
    if {$state == 4} { fail "the board lost the question" }
    append out [string range $d 20 end]
    if {[string length $out] >= $total} break
}
fconfigure stdout -translation binary
puts -nonewline $out
flush stdout
exit [expr {$state == 2 ? 0 : 1}]
