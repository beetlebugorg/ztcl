# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A WebSocket echo server for the demo docs/site/playground/websocket.html:
# it sends back each text and binary message. It listens on the loopback
# address only.
#
#   ztcl --allow package,socket,channels,event,clock examples/websocket/echo-server.tcl ?PORT?
#
# PORT is 8080 by default, and 0 takes a free port. The server prints
# its URL.

package require ztcl::websocket

proc accept {tok} {ztcl::websocket onmessage $tok echo}
proc echo {tok type data} {
    if {$type eq "close"} {
        catch {ztcl::websocket close $tok}
        return
    }
    ztcl::websocket send $tok $type $data
}

set port [expr {[llength $argv] ? [lindex $argv 0] : 8080}]
set srv [ztcl::websocket server $port accept]
puts "ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/"
flush stdout
vwait forever
