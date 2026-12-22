# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A static file server on the loopback address, for the tests that drive
# a headless browser. Load it with `source`. It needs the capabilities
# file, channels, socket, and event.
#
#   set base [serve::start ROOT ?-virtual {PATH TEXT ...}? ?-port N?]
#
# gives the base URL (with no end slash). The port is a free one, or N. A path maps to a file below
# ROOT. A path that ends with / gives its index.html. A virtual path
# gives its TEXT as a page. A request that gets no file adds "404 PATH"
# to `serve::failed`. Each answer closes its connection. The server runs
# in the event loop of the script.

namespace eval serve {
    variable root ""
    variable virtual {}
    variable failed {}
    variable buf
    variable types {.html text/html .mjs text/javascript .js text/javascript .css text/css .wasm application/wasm .svg image/svg+xml .ttf font/ttf .woff2 font/woff2 .png image/png .jpg image/jpeg .webp image/webp .json application/json .txt text/plain}
}

proc serve::start {dir args} {
    variable root
    variable virtual
    set root [file normalize $dir]
    set port 0
    foreach {o v} $args {
        switch -- $o {
            -virtual {set virtual $v}
            -port {set port $v}
            default {error "serve::start: unknown option $o"}
        }
    }
    set srv [socket -server ::serve::accept -myaddr 127.0.0.1 $port]
    return http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]
}

proc serve::accept {sock addr port} {
    variable buf
    fconfigure $sock -blocking 0 -translation binary
    set buf($sock) ""
    fileevent $sock readable [list ::serve::read $sock]
}

proc serve::read {sock} {
    variable buf
    variable root
    variable virtual
    variable types
    variable failed
    if {[catch {::read $sock} d]} {serve::end $sock; return}
    append buf($sock) $d
    if {[string first "\r\n\r\n" $buf($sock)] < 0} {
        if {[eof $sock]} {serve::end $sock}
        return
    }
    fileevent $sock readable {}
    set p [lindex [split [lindex [split [lindex [split $buf($sock) \n] 0] " "] 1] ?] 0]
    while {[regexp -indices {%([0-9a-fA-F][0-9a-fA-F])} $p m h]} {
        set p [string replace $p {*}$m [format %c [scan [string range $p {*}$h] %x]]]
    }
    set type text/html
    set body ""
    set found 0
    if {[dict exists $virtual $p]} {
        set body [dict get $virtual $p]
        set body [encoding convertto utf-8 $body]
        set found 1
    } else {
        if {[string index $p end] eq "/"} {append p index.html}
        set f [file normalize [file join $root [string trimleft $p /]]]
        if {[string first $root/ $f] == 0 && [file isfile $f]} {
            set type application/octet-stream
            dict for {ext t} $types {if {[file extension $f] eq $ext} {set type $t}}
            set h [open $f rb]
            set body [::read $h]
            close $h
            set found 1
        }
    }
    if {!$found} {
        lappend failed "404 $p"
        catch {puts -nonewline $sock "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"; flush $sock}
    } else {
        catch {
            fconfigure $sock -blocking 1
            puts -nonewline $sock "HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n"
            puts -nonewline $sock $body
            flush $sock
        }
    }
    serve::end $sock
}

proc serve::end {sock} {
    variable buf
    unset -nocomplain buf($sock)
    catch {close $sock}
}
