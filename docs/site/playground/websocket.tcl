# The monitor demo of ztcl::websocket in the browser (websocket.html).
# Connect opens a WebSocket to the monitor server of
# examples/websocket/monitor-server.tcl in the ztcl program. The server
# sends one JSON message for each sample. The script shows the numbers,
# draws the charts as SVG, and sends the commands rate and top.
package require ztcl::json
set ::conn ""
set ::corebars {}
set ::rowels {}
set ::cells {}
set ::cpu {}
set ::rx {}
set ::tx {}
proc q {id} {dom query #$id}
proc log {text} {dom text [q out] "[dom text [q out]]$text\n"}
proc size {b} {
    foreach u {B KB MB GB TB} {
        if {$b < 1024 || $u eq "TB"} break
        set b [expr {$b / 1024.0}]
    }
    return [format [expr {$u eq "B" ? "%d %s" : "%.1f %s"}] [expr {$u eq "B" ? int($b) : $b}] $u]
}
proc push {name v} {
    upvar #0 $name l
    lappend l $v
    if {[llength $l] > 60} {set l [lrange $l end-59 end]}
}
# A chart is a row of 60 thin bars. The bars are made once, and each
# frame sets their heights.
proc makebars {id} {
    set bars {}
    for {set i 0} {$i < 60} {incr i} {
        set b [dom create div]
        dom class $b add bar
        dom append [q $id] $b
        lappend bars $b
    }
    return $bars
}
# Sets the bars from the last 60 values, scaled to MAX.
proc drawbars {bars values max} {
    set off [expr {60 - [llength $values]}]
    set i 0
    foreach b $bars {
        set k [expr {$i - $off}]
        set v [expr {$k >= 0 ? [lindex $values $k] : 0}]
        dom style $b height "[format %.1f [expr {min(100.0, 100.0 * $v / $max)}]]%"
        incr i
    }
}
proc makecores {n} {
    foreach b $::corebars {dom remove $b}
    set ::corebars {}
    for {set i 0} {$i < $n} {incr i} {
        set b [dom create div]
        dom class $b add bar
        dom append [q cores] $b
        lappend ::corebars $b
    }
}
proc makerows {n} {
    foreach r $::rowels {dom remove $r}
    set ::rowels {}
    set ::cells {}
    for {set i 0} {$i < $n} {incr i} {
        set r [dom create tr]
        set row {}
        for {set j 0} {$j < 4} {incr j} {
            set c [dom create td]
            dom append $r $c
            lappend row $c
        }
        dom append [q procs] $r
        lappend ::rowels $r
        lappend ::cells $row
    }
}
set ::cpubars [makebars cpuchart]
set ::rxbars [makebars rxchart]
set ::txbars [makebars txchart]
proc heard {tok type data} {
    if {$type eq "close"} {
        log "closed: [lindex $data 0] [lindex $data 1]"
        dom text [q status] "Closed."
        set ::conn ""
        return
    }
    set m [ztcl::json parse $data]
    dict with m {}
    push cpu $cpu; push rx $rx; push tx $tx
    dom text [q host] "$host, $cores cores, up [expr {$up / 3600}] h [expr {$up / 60 % 60}] min"
    dom text [q cpuv] [format "%.1f %%" $cpu]
    dom text [q memv] "[size $mem_used] of [size $mem_total]"
    dom text [q rxv] "[size $rx]/s"
    dom text [q txv] "[size $tx]/s"
    dom text [q loadv] [join $load " "]
    drawbars $::cpubars $::cpu 100
    set peak [expr {max(1024, [tcl::mathfunc::max {*}$::rx {*}$::tx])}]
    drawbars $::rxbars $::rx $peak
    drawbars $::txbars $::tx $peak
    if {[llength $percore] != [llength $::corebars]} {makecores [llength $percore]}
    set i 0
    foreach c $percore {dom style [lindex $::corebars $i] height "[expr {int($c)}]%"; incr i}
    if {[llength $top] != [llength $::rowels]} {makerows [llength $top]}
    set i 0
    foreach p $top {
        dict with p {}
        lassign [lindex $::cells $i] c0 c1 c2 c3
        dom text $c0 $pid
        dom text $c1 $name
        dom text $c2 "[format %.1f $cpu] %"
        dom text $c3 [size $rss]
        incr i
    }
}
proc send {obj} {
    if {$::conn eq ""} {log "connect first"; return}
    ztcl::websocket send $::conn $obj
    log "sent: $obj"
}
dom on [q go] click {
    if {$::conn ne ""} {ztcl::websocket close $::conn; set ::conn ""}
    set url [dom value [q url]]
    set ::cpu {}; set ::rx {}; set ::tx {}
    if {[catch {ztcl::websocket connect $url -onmessage heard} tok]} {
        log "error: $tok"
        dom text [q status] "Error: $tok"
    } else {
        set ::conn $tok
        log "connect: $url"
        dom text [q status] "Connected to $url"
    }
}
dom on [q stop] click {
    if {$::conn ne ""} {ztcl::websocket close $::conn; set ::conn ""}
    dom text [q status] "Closed."
    log "close"
}
dom on [q rate] change {
    send "{\"cmd\":\"rate\",\"ms\":[dom value [q rate]]}"
}
dom on [q topn] change {
    send "{\"cmd\":\"top\",\"n\":[dom value [q topn]]}"
}
