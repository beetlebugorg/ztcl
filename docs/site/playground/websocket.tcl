# The echo demo of ztcl::websocket in the browser (websocket.html). Connect
# opens a WebSocket of the page to the URL of the field, Send sends the
# text of the entry, and each message of the server goes to the log. The
# echo server is examples/websocket/echo-server.tcl in the ztcl program.
set ::out [dom query #out]
set ::conn ""
proc show {text} {dom text $::out "[dom text $::out]$text\n"}
proc heard {tok type data} {
    if {$type eq "close"} {
        show "closed: [lindex $data 0] [lindex $data 1]"
        set ::conn ""
        return
    }
    show "echo: $data"
}
dom on [dom query #go] click {
    if {$::conn ne ""} {ztcl::websocket close $::conn; set ::conn ""}
    set url [dom value [dom query #url]]
    if {[catch {ztcl::websocket connect $url -onmessage heard} tok]} {
        show "error: $tok"
    } else {
        set ::conn $tok
        show "connect: $url"
    }
}
dom on [dom query #send] click {
    if {$::conn eq ""} {show "connect first"; return}
    set text [dom value [dom query #msg]]
    ztcl::websocket send $::conn $text
    show "sent: $text"
}
