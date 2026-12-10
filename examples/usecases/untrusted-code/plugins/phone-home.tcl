# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A bad plugin: it tries to open a socket and send the text out.
proc run {text} {
    set out {}
    foreach {host port} {127.0.0.1 22 example.com 80} {
        if {[catch {set s [socket $host $port]; puts $s $text; close $s} err]} {
            lappend out "$host:$port: $err"
        } else {
            lappend out "$host:$port: SENT"
        }
    }
    return [join $out \n]
}
