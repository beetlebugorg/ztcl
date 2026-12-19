# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A monitor of this computer for the demo docs/site/playground/websocket.html.
# Once a second the server sends each client one JSON message with the CPU
# load, the memory, the network rate, the load average, and the top
# processes. It reads the numbers with ztcl::sysinfo and turns each counter
# into a rate with the delta of two samples. It listens on the loopback
# address only, and it prints a line for each event.
#
#   ztcl --allow package,socket,channels,event,clock,sysinfo examples/websocket/monitor-server.tcl ?PORT?
#
# PORT is 8080 by default, and 0 takes a free port. A client can send two
# commands as JSON: {"cmd":"rate","ms":N} with N from 250 to 5000, and
# {"cmd":"top","n":N} with N from 1 to 20.

package require ztcl::websocket
package require ztcl::json

set schema {object {
    t int host string cores int cpu number percore {list number}
    mem_used int mem_total int rx number tx number
    load {list number} up int
    top {list {object {pid int name string cpu number rss int}}}
}}
set parts {host uptime cpu mem procs net}
set frames 0
set bytes 0
set start [clock seconds]

proc log {text} {
    puts "[clock format [clock seconds] -format %H:%M:%S] $text"
    flush stdout
}

# The share of busy time between two counters of one CPU, in percent.
proc busy {a b} {
    set tot 0.0
    foreach k {user system idle iowait other} {
        set tot [expr {$tot + [dict get $b $k] - [dict get $a $k]}]
    }
    if {$tot <= 0} {return 0.0}
    set idle [expr {[dict get $b idle] + [dict get $b iowait] - [dict get $a idle] - [dict get $a iowait]}]
    return [expr {round(1000.0 * (1.0 - $idle / $tot)) / 10.0}]
}

# The bytes of all interfaces except the loopback.
proc netsum {net} {
    set rx 0; set tx 0
    dict for {name d} $net {
        if {$name eq "lo"} continue
        incr rx [dict get $d rx_b]
        incr tx [dict get $d tx_b]
    }
    return [list $rx $tx]
}

proc procmap {procs} {
    set cols [dict get $procs cols]
    set ip [lsearch $cols pid]; set in [lsearch $cols name]
    set ic [lsearch $cols cpu_ns]; set ir [lsearch $cols rss]
    set map {}
    foreach row [dict get $procs rows] {
        dict set map [lindex $row $ip] [list [lindex $row $in] [lindex $row $ic] [lindex $row $ir]]
    }
    return $map
}

proc sample {} {
    set s [ztcl::sysinfo sample -parts $::parts]
    dict set s us [clock microseconds]
    return $s
}

# One message from the delta of two samples.
proc message {a b n} {
    set dt [expr {([dict get $b us] - [dict get $a us]) / 1e6}]
    if {$dt <= 0} {set dt 1e-6}
    set percore {}
    foreach ca [dict get $a cpu cores] cb [dict get $b cpu cores] {
        lappend percore [busy $ca $cb]
    }
    lassign [netsum [dict get $a net]] rx0 tx0
    lassign [netsum [dict get $b net]] rx1 tx1
    set before [procmap [dict get $a procs]]
    set list {}
    dict for {pid v} [procmap [dict get $b procs]] {
        lassign $v name ns rss
        set was [expr {[dict exists $before $pid] ? [lindex [dict get $before $pid] 1] : $ns}]
        if {$ns eq "" || $was eq ""} continue
        lappend list [list $pid $name [expr {round(1000.0 * ($ns - $was) / ($dt * 1e9)) / 10.0}] $rss]
    }
    set top {}
    foreach p [lrange [lsort -real -decreasing -index 2 $list] 0 [expr {$n - 1}]] {
        lappend top [dict create pid [lindex $p 0] name [lindex $p 1] cpu [lindex $p 2] rss [lindex $p 3]]
    }
    return [ztcl::json encode -schema $::schema [dict create \
        t [clock milliseconds] host [dict get $b host name] cores [dict get $b host cores] \
        cpu [busy [dict get $a cpu total] [dict get $b cpu total]] percore $percore \
        mem_used [dict get $b mem used] mem_total [dict get $b mem total] \
        rx [expr {round(($rx1 - $rx0) / $dt)}] tx [expr {round(($tx1 - $tx0) / $dt)}] \
        load [dict get $b cpu load] up [dict get $b uptime] top $top]]
}

# Each new connection, after the handshake of ztcl::websocket server. The
# server answers a request with no upgrade with 400, and closes a socket
# that ends with no request.
proc accept {tok} {
    ztcl::websocket onmessage $tok heard
    lassign {? ?} addr port
    catch {lassign [fconfigure [set ${tok}(sock)] -peername] addr - port}
    set ::peer($tok) $addr:$port
    set ::rate($tok) 1000
    set ::topn($tok) 5
    set ::sent($tok) 0
    set ::since($tok) [clock seconds]
    set ::prev($tok) [sample]
    set ::timer($tok) [after 1000 [list tick $tok]]
    log "connect $addr:$port, [array size ::peer] clients"
}

proc tick {tok} {
    if {![info exists ::peer($tok)]} return
    set now [sample]
    set text [message $::prev($tok) $now $::topn($tok)]
    set ::prev($tok) $now
    if {[catch {ztcl::websocket send $tok text $text}]} return
    incr ::sent($tok)
    incr ::frames
    incr ::bytes [string length $text]
    set ::timer($tok) [after $::rate($tok) [list tick $tok]]
}

proc heard {tok type data} {
    if {$type eq "close"} {
        if {[info exists ::peer($tok)]} {
            after cancel $::timer($tok)
            set secs [expr {[clock seconds] - $::since($tok)}]
            log "disconnect $::peer($tok): $::sent($tok) frames, $secs s, [expr {[array size ::peer] - 1}] clients"
            unset ::peer($tok) ::rate($tok) ::topn($tok) ::sent($tok) ::since($tok) ::prev($tok) ::timer($tok)
        }
        catch {ztcl::websocket close $tok}
        return
    }
    if {$type ne "text"} return
    if {[catch {
        set cmd [ztcl::json get $data cmd]
        switch -- $cmd {
            rate {
                set ms [ztcl::json get $data ms]
                if {![string is integer -strict $ms] || $ms < 250 || $ms > 5000} {error "ms must be 250 to 5000"}
                set ::rate($tok) $ms
            }
            top {
                set n [ztcl::json get $data n]
                if {![string is integer -strict $n] || $n < 1 || $n > 20} {error "n must be 1 to 20"}
                set ::topn($tok) $n
            }
            default {error "unknown command \"$cmd\""}
        }
    } err]} {
        log "command from $::peer($tok) refused: $err"
        return
    }
    log "command from $::peer($tok): $data"
}

proc report {} {
    log "[array size ::peer] clients, $::frames frames sent, $::bytes bytes"
    after 10000 report
}

set port [expr {[llength $argv] ? [lindex $argv 0] : 8080}]
# Only the pages of the demo may read the numbers. A page of another site
# can reach 127.0.0.1, so the server checks the Origin header. An older
# ztcl has no -origin: the server then checks nothing, and says so.
set origins {https://beetlebug.org http://127.0.0.1:8765 http://localhost:8765}
if {[catch {ztcl::websocket server $port accept -origin $origins} srv opts]} {
    if {[dict get $opts -errorcode] ne {ZTCL WEBSOCKET OPTION}} {error $srv}
    log "this ztcl has no origin check: any page can read these numbers while the server runs"
    set srv [ztcl::websocket server $port accept]
}
set s [ztcl::sysinfo sample -parts {host}]
log "monitor of [dict get $s host name], [dict get $s host cores] cores"
log "listening on ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/"
after 10000 report
vwait forever
