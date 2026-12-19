# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Prints each stats datagram of a TclOS board (UDP port 5140, one each
# second, the text of `tclos::stats`) on one line with the time and the
# address of the board, and appends the line to LOG (ztcl#2524). A line
# end in a datagram prints as " | ".
#
#   ztcl --allow socket,channels,file,clock,event --net any --tclsh tools/pi/listen.tcl ?LOG? ?-port N?
#
# LOG defaults to pi-stats.log in the current folder.

set log pi-stats.log
set port 5140
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    if {$a eq "-port"} { set port [lindex $argv [incr i]] } else { set log $a }
}
set s [ztcl::socket udp -myport $port -reuseaddr 1]
fconfigure $s -translation binary -blocking 0 -buffering none
set f [open $log a]
fconfigure $f -buffering line
fconfigure stdout -buffering line

# One read of the channel takes one datagram.
proc take {} {
    global s f
    set d [read $s]
    if {$d eq ""} return
    set peer [lindex [fconfigure $s -peer] 0]
    set line "[clock format [clock seconds] -format %T] $peer [string map [list \n { | }] [encoding convertfrom utf-8 $d]]"
    puts $line
    puts $f $line
}
fileevent $s readable take
vwait forever
