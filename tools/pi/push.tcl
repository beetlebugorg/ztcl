# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Sends a kernel image to a TclOS board over Wi-Fi (ztcl#2524). The
# board starts it with no reset and no SD card swap, as a trial: a reset
# goes back to the kept image.
#
#   ztcl --allow socket,channels,file,clock,event --net any --tclsh tools/pi/push.tcl BOARD_IP IMAGE ?WINDOW? ?RATE?
#
# The image goes as gzip, in chunks of 1408 bytes to UDP port 5141:
# "ZTKZ" (total length, CRC-32 of the gzip, offset) and the bytes. The
# board answers each chunk with "ZTKB" (offset, bytes it has, state).
# State 2 is a wrong CRC, 3 is no TclOS kernel in the image, and 4 is a
# gzip that does not inflate. The chunks go out at RATE a second (600),
# at most WINDOW (32) with no answer. A chunk with no answer after the
# resend time goes again. The resend time follows the measured round
# trip: srtt + 4 * rttvar, as in TCP (RFC 6298), at least 20 ms.

lassign $argv board path W rate
if {$board eq "" || $path eq ""} { puts stderr "use: push.tcl BOARD_IP IMAGE ?WINDOW? ?RATE?"; exit 2 }
if {$W eq ""} { set W 32 }
if {$rate eq ""} { set rate 600.0 }

set f [open $path rb]
set raw [read $f]
close $f
set img [zlib gzip $raw -level 6]
set crc [zlib crc32 $img]
set C 1408
set n [expr {([string length $img] + $C - 1) / $C}]

set s [ztcl::socket udp]
fconfigure $s -translation binary -blocking 0 -buffering full -remote [list $board 5141]

set msgs {2 "the board found a wrong CRC" 3 "the board found no TclOS kernel in the image" 4 "the board could not inflate the image"}
array set acked {}
set left $n
set queue {}
for {set i 0} {$i < $n} {incr i} { lappend queue $i }
array set inflight {}
array set resent {}
set srtt ""
set rttvar 0.0
set sent 0
proc now {} { expr {[clock microseconds] / 1e6} }
set t0 [now]
set last $t0
set nextSend $t0
set shown 0

proc rto {} {
    global srtt rttvar
    expr {$srtt eq "" ? 0.1 : max(0.02, $srtt + 4 * $rttvar)}
}

while 1 {
    set t [now]
    while {[llength $queue] && [array size inflight] < $W && $t >= $nextSend} {
        set queue [lassign $queue i]
        if {[info exists acked($i)]} continue
        set off [expr {$i * $C}]
        puts -nonewline $s [binary format a4iuiuiu ZTKZ [string length $img] $crc $off][string range $img $off [expr {$off + $C - 1}]]
        if {[catch {flush $s}]} { set queue [linsert $queue 0 $i]; break }
        incr sent
        set inflight($i) $t
        set nextSend [expr {max($nextSend + 1.0 / $rate, $t - 0.005)}]
    }
    set got 0
    while {[set d [read $s]] ne ""} {
        incr got
        if {[string range $d 0 3] ne "ZTKB"} continue
        binary scan $d @4iuiuiu off have state
        set t [now]
        if {[dict exists $msgs $state]} {
            puts stderr [format "%s (%.1f s, %d chunks for %d)" [dict get $msgs $state] [expr {$t - $t0}] $sent $n]
            exit 1
        }
        set i [expr {$off / $C}]
        set last $t
        if {$i < $n && ![info exists acked($i)]} {
            set acked($i) 1
            incr left -1
            if {[info exists inflight($i)]} {
                set sentAt $inflight($i)
                unset inflight($i)
                if {![info exists resent($i)]} {
                    set r [expr {$t - $sentAt}]
                    if {$srtt eq ""} {
                        set srtt $r
                        set rttvar [expr {$r / 2}]
                    } else {
                        set rttvar [expr {0.75 * $rttvar + 0.25 * abs($srtt - $r)}]
                        set srtt [expr {0.875 * $srtt + 0.125 * $r}]
                    }
                }
            }
        }
    }
    set t [now]
    set limit [rto]
    foreach i [array names inflight] {
        if {$t - $inflight($i) > $limit} {
            unset inflight($i)
            set resent($i) 1
            set queue [linsert $queue 0 $i]
        }
    }
    # The board checks the CRC, inflates the image, and starts it.
    if {$left == 0} break
    if {$t - $t0 > 5 * ($shown + 1)} {
        incr shown
        puts [format "%.0f s: %d of %d chunks, srtt %.1f ms" [expr {$t - $t0}] [expr {$n - $left}] $n [expr {($srtt eq "" ? 0 : $srtt) * 1000}]]
    }
    if {$t - $last > 10} {
        if {$left == 1} {
            puts "all chunks sent; the last answer did not come: the board starts the image"
            break
        }
        puts stderr "no answer from the board: [expr {$n - $left}] of $n chunks"
        exit 1
    }
    if {!$got} { after 1 }
}
set dt [expr {[now] - $t0}]
puts [format "%d bytes as %d: sent in %.1f s (%.0f KB/s of image, %d chunks for %d, srtt %.1f ms)" \
    [string length $raw] [string length $img] $dt [expr {[string length $raw] / $dt / 1024}] $sent $n [expr {($srtt eq "" ? 0 : $srtt) * 1000}]]
puts "pushed over the Wi-Fi: on trial"
