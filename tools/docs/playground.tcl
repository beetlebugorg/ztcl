# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Serves the demo pages of the playground (docs/site/playground/) at the
# paths of the built site, with the libraries of web/ and zig-out/lib/,
# on the loopback address. tools/docs/web-demos.tcl sources it. Run as a
# program, it prints the URL of the playground and serves until stopped.
#
#   zig build wasm-host
#   ztcl --allow file,channels,socket,event --tclsh tools/docs/playground.tcl ?PORT?

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]

# A static file server on the loopback address. serve RESOLVER gives the
# base URL. RESOLVER is a command prefix that gets the decoded path of a
# request and gives a file, or an empty string for a 404. Each answer
# closes its connection. srvUnder ROOT gives a RESOLVER for the files
# below ROOT.
set srvTypes {.html text/html .mjs text/javascript .js text/javascript .css text/css .wasm application/wasm .svg image/svg+xml .ttf font/ttf .woff2 font/woff2 .png image/png .jpg image/jpeg .webp image/webp .json application/json .txt text/plain}
proc serve {resolver} {
    set ::srvResolver $resolver
    set srv [socket -server srvAccept -myaddr 127.0.0.1 [expr {[info exists ::srvPort] ? $::srvPort : 0}]]
    return http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]
}
proc srvUnder {root path} {
    set root [file normalize $root]
    set f [file normalize [file join $root [string trimleft $path /]]]
    expr {[string first $root/ $f] == 0 ? $f : ""}
}
proc srvAccept {sock addr port} {
    fconfigure $sock -blocking 0 -translation binary
    set ::srvBuf($sock) ""
    fileevent $sock readable [list srvRead $sock]
}
proc srvRead {sock} {
    if {[catch {read $sock} d]} {srvEnd $sock; return}
    append ::srvBuf($sock) $d
    if {[string first "\r\n\r\n" $::srvBuf($sock)] < 0} {
        if {[eof $sock]} {srvEnd $sock}
        return
    }
    fileevent $sock readable {}
    set target [lindex [split [lindex [split $::srvBuf($sock) \n] 0] " "] 1]
    set p [lindex [split $target ?] 0]
    while {[regexp -indices {%([0-9a-fA-F][0-9a-fA-F])} $p m h]} {
        set p [string replace $p {*}$m [format %c [scan [string range $p {*}$h] %x]]]
    }
    if {[string index $p end] eq "/"} {append p index.html}
    set f [{*}$::srvResolver $p]
    if {$f eq "" || ![file isfile $f]} {
        catch {puts -nonewline $sock "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"; flush $sock}
    } else {
        set type application/octet-stream
        dict for {ext t} $::srvTypes {if {[file extension $f] eq $ext} {set type $t}}
        set h [open $f rb]
        set body [read $h]
        close $h
        catch {
            fconfigure $sock -blocking 1
            puts -nonewline $sock "HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n"
            puts -nonewline $sock $body
            flush $sock
        }
    }
    srvEnd $sock
}
proc srvEnd {sock} {
    unset -nocomplain ::srvBuf($sock)
    catch {close $sock}
}

# The file of a path of the site, as tools/build-docs.py puts it.
proc fileOf {path} {
    global root
    if {[string match /assets/* $path]} {return [file join $root docs/site [string range $path 8 end]]}
    if {![string match /playground/* $path]} {return ""}
    set name [string range $path 12 end]
    if {[string first / $name] >= 0 || [string first .. $name] >= 0} {return ""}
    if {[file extension $name] eq ".wasm"} {return [file join $root zig-out/lib $name]}
    if {[file exists [file join $root web $name]]} {return [file join $root web $name]}
    return [file join $root docs/site/playground $name]
}

if {[file normalize $::argv0] eq [file normalize [info script]]} {
    set ::srvPort [expr {[llength $argv] ? [lindex $argv 0] : 8000}]
    puts "[serve fileOf]/playground/"
    flush stdout
    vwait forever
}
