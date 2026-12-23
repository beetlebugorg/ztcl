# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A small HTTP/1.1 server on 127.0.0.1 for the tests of httpPipeline.test
# (ztcl#2611). Section (4) of that file says what its server must do.
#
#   ztcl --allow socket,channels,event,clock --tclsh tools/suite/httpserver.tcl
#
# It prints `port N` when it listens on the free port N, and ends when its
# standard input ends, so it does not outlive the program that started it.
# It runs on tclsh too: the reference of the tests uses the same server.
#
# A connection is a coroutine. It reads one request at a time, so the
# requests of a pipeline wait in the socket, and the responses go out in
# their order:
#
# 1. It waits for a request for `idle` ms, then closes the connection.
# 2. It reads the head and the body, and takes `delay` and `close` from
#    the query string, or from the body of a POST.
# 3. It waits `delay` seconds, and sends the page with status 200.
# 4. After `close=y` or a request with `Connection: close`, it closes the
#    connection in two steps: first only the write side, then the rest at
#    the end of the input or after `linger` ms. A close with unread requests
#    in the socket makes the kernel send a reset, and the client can lose
#    the last response.

namespace eval server {
    variable idle 1000
    variable linger 2000
    # The body and the size of the chunks of each page. A size of 0 is a
    # body with a Content-Length.
    variable pages
    variable k
    foreach {name lines chunk} {privacy 40 0 conditions 300 1000 welcome 120 4096} {
        set body "<html><head><title>$name</title></head><body>\n"
        for {set k 1} {$k <= $lines} {incr k} {append body "<p>Line $k of the page $name.</p>\n"}
        dict set pages $name [list [append body "</body></html>\n"] $chunk]
    }
}

# Writes a line to the log file of the first argument: the connection and
# what it did. A check of the marks of the client reads it.
proc server::note {text} {
    variable log
    if {$log ne ""} {
        chan puts $log "[string trimleft [info coroutine] :] $text"
        chan flush $log
    }
}

proc server::accept {chan host port} {
    variable count
    # A buffer that holds each response: with two writes, the second waits
    # about 40 ms for the ACK of the first (the algorithm of Nagle).
    chan configure $chan -blocking 0 -translation binary -buffering full -buffersize 65536
    coroutine conn[incr count] server::connection $chan
}

# Waits until `chan` has input, for `ms` at most. Gives 0 after that time.
proc server::wait {chan ms} {
    set timer [after $ms [list [info coroutine] 0]]
    chan event $chan readable [list [info coroutine] 1]
    set got [yield]
    after cancel $timer
    chan event $chan readable {}
    return $got
}

# The next line of the head, or an error at the end or after `ms`.
proc server::line {chan ms} {
    while {[chan gets $chan line] < 0} {
        if {[chan eof $chan]} {error "the client closed the connection"}
        if {![wait $chan $ms]} {error "no request in time"}
    }
    return [string trimright $line \r]
}

proc server::body {chan size} {
    set body ""
    while {[string length $body] < $size} {
        append body [chan read $chan [expr {$size - [string length $body]}]]
        if {[string length $body] >= $size} break
        if {[chan eof $chan]} {error "the client closed the connection"}
        if {![wait $chan 10000]} {error "no body in time"}
    }
    return $body
}

# The dict of the names and the values of a query string.
proc server::query {text} {
    set out {}
    foreach pair [split $text &] {
        regexp {^([^=]*)=?(.*)$} $pair - name value
        dict set out $name $value
    }
    return $out
}

proc server::connection {chan} {
    variable idle
    variable linger
    note open
    # An error is the end of the input or of the time: nothing is unread.
    if {![catch {while {[request $chan $idle]} {}}]} {catch {
        chan close $chan write
        set end [expr {[clock milliseconds] + $linger}]
        while {![chan eof $chan] && [set left [expr {$end - [clock milliseconds]}]] > 0} {
            wait $chan $left
            chan read $chan
        }
    }}
    catch {chan close $chan}
    note close
}

# Serves one request. Gives 1 when the connection stays open.
proc server::request {chan idle} {
    variable pages
    # A client can send an empty line before a request (RFC 9112, 2.2).
    while {[set first [line $chan $idle]] eq ""} {}
    lassign [split $first] method target version
    set head {}
    while {[set l [line $chan 10000]] ne ""} {
        regexp {^([^:]*):\s*(.*?)\s*$} $l - name value
        dict set head [string tolower $name] $value
    }
    set size [expr {[dict exists $head content-length] ? [dict get $head content-length] : 0}]
    set body [body $chan $size]
    note "$method $target"
    regexp {\?(.*)$} $target - args
    set args [expr {[info exists args] ? [query $args] : {}}]
    if {$method eq "POST"} {set args [dict merge $args [query $body]]}
    set page [expr {[dict exists $args page] ? [dict get $args page] : ""}]

    if {[dict exists $args delay]} {
        after [expr {int([dict get $args delay] * 1000)}] [info coroutine]
        yield
    }
    set keep [expr {$version eq "HTTP/1.1"}]
    if {[dict exists $head connection]} {
        set c [string tolower [dict get $head connection]]
        if {[string match *close* $c]} {set keep 0} elseif {[string match *keep-alive* $c]} {set keep 1}
    }
    if {[dict exists $args close] && [dict get $args close] eq "y"} {set keep 0}
    if {$method ni {GET HEAD POST} || ![dict exists $pages $page]} {
        reply $chan $method "404 Not Found" "No such page.\n" 0 0
        return 0
    }
    reply $chan $method "200 OK" {*}[dict get $pages $page] $keep
    return $keep
}

proc server::reply {chan method status body chunk keep} {
    set out "HTTP/1.1 $status\r\nDate: [clock format [clock seconds] -gmt 1 -format {%a, %d %b %Y %T GMT}]\r\nContent-Type: text/html; charset=utf-8\r\n"
    append out [expr {$chunk ? "Transfer-Encoding: chunked" : "Content-Length: [string length $body]"}] \r\n
    append out [expr {$keep ? "Keep-Alive: timeout=1\r\nConnection: Keep-Alive" : "Connection: close"}] \r\n\r\n
    if {$method eq "HEAD"} {
        # The head only.
    } elseif {$chunk} {
        for {set k 0} {$k < [string length $body]} {incr k $chunk} {
            set part [string range $body $k [expr {$k + $chunk - 1}]]
            append out [format %x [string length $part]] \r\n $part \r\n
        }
        append out 0\r\n\r\n
    } else {
        append out $body
    }
    chan puts -nonewline $chan $out
    chan flush $chan
}

set server::log [expr {[llength $argv] ? [open [lindex $argv 0] w] : ""}]
set listener [socket -server server::accept -myaddr 127.0.0.1 0]
puts "port [lindex [chan configure $listener -sockname] 2]"
flush stdout
chan configure stdin -blocking 0
chan event stdin readable {if {[chan read stdin] eq "" && [chan eof stdin]} {set done 1}}
vwait done
