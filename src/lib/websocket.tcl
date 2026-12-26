# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::websocket 1.0: a WebSocket client and server (RFC
# 6455) on the sockets of ztcl. src/tcllib.zig has this file.
#
# A connection is a token, the name of an array in the namespace. The
# socket is in binary mode and does not block. Each readable event
# appends the bytes to a buffer and takes each whole frame from it: a
# ping gets its pong at once, a close gets its close, the parts of a
# fragmented message join, and each whole message goes to the queue of
# the connection, or to the -onmessage script when the connection has
# one. recv waits in the event loop (vwait) for the queue, with a
# timeout. A client masks each frame that it sends and a server does
# not, as the RFC says. The limits of a frame and of a message close the
# connection with the code 1009.
#
# The handshake of a client sends the key, a random 16 bytes in base64,
# and checks that Sec-WebSocket-Accept is the base64 of the SHA-1 of the
# key and the GUID of the RFC. ws:// uses socket, and wss:// uses
# tls::socket. The network policy of socket applies to each address.
# The package needs the event loop (after, vwait, fileevent).

# In the browser (ztcl-host.wasm with the group "websocket" of web::
# granted), a connection is a WebSocket of the page: the browser does
# the handshake, the frames, and TLS. Each event of the WebSocket runs
# from runEvents of the page. connect gives the token at once, in the
# state connecting, and send keeps each message until the open event.
# recv cannot wait, so a script takes its messages with -onmessage.
# src/wasm.zig runs this file when the page grants the group.
if {[info commands ::socket] eq "" && [info commands ::web::new] ne ""} {
    namespace eval ::ztcl::websocket {
        variable count 0
        namespace export accept connect server send recv ping close onmessage state
        namespace ensemble create -subcommands {accept connect server send recv ping close onmessage state}
    }

    proc ::ztcl::websocket::Options {args defaults} {
        if {[llength $args] & 1} {
            return -code error -errorcode {ZTCL WEBSOCKET OPTION} "missing value for option \"[lindex $args end]\""
        }
        set opts $defaults
        foreach {k v} $args {
            if {![dict exists $defaults $k]} {
                return -code error -errorcode {ZTCL WEBSOCKET OPTION} "bad option \"$k\": must be [join [dict keys $defaults] {, }]"
            }
            dict set opts $k $v
        }
        return $opts
    }

    proc ::ztcl::websocket::Conn {tok} {
        upvar #0 $tok s
        if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    }

    # Gives a message to -onmessage, or to the queue of the connection.
    proc ::ztcl::websocket::Deliver {tok type data} {
        upvar #0 $tok s
        if {![info exists s(state)]} return
        if {$s(onmessage) ne ""} {
            uplevel #0 [list {*}$s(onmessage) $tok $type $data]
        } else {
            lappend s(queue) [list $type $data]
        }
    }

    proc ::ztcl::websocket::Opened {tok} {
        upvar #0 $tok s
        if {![info exists s(state)] || $s(state) ne "connecting"} return
        set s(state) open
        foreach m $s(pending) {send $tok {*}$m}
        set s(pending) {}
    }

    # A message over -maxmessage closes the connection, as the native
    # side does. The browser does not give the frames, so -maxframe has
    # no use here. A script can send only the close code 1000 or 3000 to
    # 4999, so the close frame has the code 4009, and the state has the
    # code 1009 of the native side.
    proc ::ztcl::websocket::Got {tok binary data} {
        upvar #0 $tok s
        if {![info exists s(state)] || $s(state) eq "closed"} return
        # The bytes of the message: the page has no encoding command.
        set n [string length $data]
        if {!$binary} {
            incr n [regexp -all {[\u0080-\u07ff]} $data]
            incr n [expr {2 * [regexp -all {[\u0800-\uffff]} $data]}]
        }
        if {$n > $s(maxmessage)} {
            set w $s(web)
            set s(web) {}
            set s(state) closed
            set s(code) 1009
            set s(reason) "message too big"
            catch {web::call $w close 4009 "message too big"}
            catch {web::release $w}
            Deliver $tok close [list 1009 "message too big"]
            return
        }
        Deliver $tok [expr {$binary ? "binary" : "text"}] $data
    }

    # The close event: the state is closed, and the handle of the
    # WebSocket and its listeners go, so the script has no need to call
    # close to free them. The token stays until close, for state and recv.
    proc ::ztcl::websocket::Gone {tok event} {
        upvar #0 $tok s
        set code 1006
        set reason ""
        if {$event ne ""} {
            catch {set code [web::get $event code]}
            catch {set reason [web::get $event reason]}
            web::release $event
        }
        if {![info exists s(state)] || $s(state) eq "closed"} return
        set s(state) closed
        set s(code) $code
        set s(reason) $reason
        set w $s(web)
        set s(web) {}
        catch {web::release $w}
        Deliver $tok close [list $code $reason]
    }

    # ztcl::websocket connect URL ?-protocols LIST? ?-onmessage SCRIPT?
    #     ?-timeout MS? ?-maxframe N? ?-maxmessage N?
    # The browser has its own timeout, and gives whole messages: -timeout
    # and -maxframe are taken and not used, and -maxmessage closes the
    # connection with a message over it. -headers is an error.
    proc ::ztcl::websocket::connect {url args} {
        variable count
        set o [Options $args {-timeout 10000 -headers {} -maxframe 16777216 -maxmessage 67108864 -onmessage {} -protocols {}}]
        if {[dict get $o -headers] ne ""} {
            return -code error -errorcode {ZTCL WEBSOCKET BROWSER} "the browser sets the headers of a WebSocket: leave out -headers, and give the subprotocols with -protocols"
        }
        if {![regexp {^wss?://} $url]} {
            return -code error -errorcode {ZTCL WEBSOCKET URL} "bad URL \"$url\": must be ws://HOST?:PORT?/PATH or wss://..."
        }
        set w [web::new WebSocket $url [dict get $o -protocols]]
        web::set $w binaryType arraybuffer
        set tok ::ztcl::websocket::ws[incr count]
        upvar #0 $tok s
        array set s {state connecting code {} reason {} queue {} pending {}}
        set s(web) $w
        set s(maxmessage) [dict get $o -maxmessage]
        set s(onmessage) [dict get $o -onmessage]
        web::on $w open [list ::ztcl::websocket::Opened $tok]
        web::on $w message [list ::ztcl::websocket::Got $tok %binary %data]
        web::on $w close [list ::ztcl::websocket::Gone $tok %event]
        return $tok
    }

    proc ::ztcl::websocket::server {args} {
        return -code error -errorcode {ZTCL WEBSOCKET BROWSER} "a page cannot listen: ztcl::websocket server is not in the browser"
    }

    proc ::ztcl::websocket::accept {args} {
        return -code error -errorcode {ZTCL WEBSOCKET BROWSER} "a page has no sockets: ztcl::websocket accept is not in the browser"
    }

    # ztcl::websocket send TOKEN ?text|binary? DATA
    proc ::ztcl::websocket::send {tok args} {
        Conn $tok
        upvar #0 $tok s
        switch [llength $args] {
            1 {set type text; set data [lindex $args 0]}
            2 {lassign $args type data}
            default {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::websocket send token ?text|binary? data\""}
        }
        if {$type ni {text binary}} {return -code error -errorcode {ZTCL WEBSOCKET TYPE} "bad type \"$type\": must be text or binary"}
        switch -- $s(state) {
            connecting {lappend s(pending) [list $type $data]}
            open {
                if {$type eq "text"} {
                    web::call $s(web) send $data
                } else {
                    web::call -bytes $s(web) send $data
                }
            }
            default {return -code error -errorcode {ZTCL WEBSOCKET CLOSED} "the connection is closed: $s(code) $s(reason)"}
        }
        return
    }

    # ztcl::websocket recv TOKEN ?-timeout MS?
    # Gives a message of the queue. The browser cannot wait in a call.
    proc ::ztcl::websocket::recv {tok args} {
        Conn $tok
        upvar #0 $tok s
        Options $args {-timeout 10000}
        if {$s(onmessage) ne ""} {return -code error -errorcode {ZTCL WEBSOCKET MODE} "the connection has -onmessage"}
        if {![llength $s(queue)]} {
            return -code error -errorcode {ZTCL WEBSOCKET MODE} "recv cannot wait in the browser: take the messages with -onmessage"
        }
        set m [lindex $s(queue) 0]
        set s(queue) [lrange $s(queue) 1 end]
        return $m
    }

    proc ::ztcl::websocket::ping {tok {data ""}} {
        Conn $tok
        return -code error -errorcode {ZTCL WEBSOCKET BROWSER} "the browser sends the pings of a WebSocket: ping is not in the browser"
    }

    # ztcl::websocket close TOKEN ?CODE? ?REASON?
    # Starts the close and frees the token. The browser takes the code
    # 1000 or a code of 3000 to 4999 from a script.
    proc ::ztcl::websocket::close {tok {code 1000} {reason ""}} {
        Conn $tok
        upvar #0 $tok s
        if {![string is integer -strict $code] || ($code != 1000 && ($code < 3000 || $code > 4999))} {
            return -code error -errorcode {ZTCL WEBSOCKET CODE} "bad close code \"$code\": the browser takes 1000 or 3000 to 4999"
        }
        # The browser refuses a reason of more than 123 bytes of UTF-8.
        if {$s(web) ne ""} {
            if {$s(state) in {connecting open}} {web::call $s(web) close $code $reason}
            web::release $s(web)
        }
        unset s
        return
    }

    # ztcl::websocket onmessage TOKEN ?SCRIPT?
    proc ::ztcl::websocket::onmessage {tok args} {
        Conn $tok
        upvar #0 $tok s
        if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::websocket onmessage token ?script?\""}
        if {![llength $args]} {return $s(onmessage)}
        set s(onmessage) [lindex $args 0]
        set q $s(queue)
        set s(queue) {}
        foreach m $q {Deliver $tok {*}$m}
        return
    }

    # ztcl::websocket state TOKEN
    # Gives connecting, open, or closed, and the code and reason of a close.
    proc ::ztcl::websocket::state {tok} {
        Conn $tok
        upvar #0 $tok s
        return [list $s(state) $s(code) $s(reason)]
    }

    # A page with no full package command has the commands all the same.
    catch {package provide ztcl::websocket 1.0}
    return
}

# The package needs the capabilities socket, channels, and event.
foreach cmd {socket fileevent vwait after} {
    if {[info commands $cmd] eq ""} {
        error "ztcl::websocket needs the capabilities socket, channels, and event, or in the browser the group \"websocket\" of web::: no command \"$cmd\"" {} {ZTCL WEBSOCKET CAPABILITY}
    }
}

package require ztcl::crypto

namespace eval ::ztcl::websocket {
    variable guid 258EAFA5-E914-47DA-95CA-C5AB0DC85B11
    variable count 0
    namespace export accept connect server send recv ping close onmessage state
    namespace ensemble create -subcommands {accept connect server send recv ping close onmessage state}
}

# ---- Frames -----------------------------------------------------------

# The bytes of one frame: FIN set, the opcode, the length, and with a
# mask, the 4 bytes of the mask and the masked payload.
proc ::ztcl::websocket::Frame {opcode data mask} {
    set n [string length $data]
    set b1 [expr {0x80 | $opcode}]
    set m [expr {$mask ? 0x80 : 0}]
    if {$n < 126} {
        set head [binary format cc $b1 [expr {$m | $n}]]
    } elseif {$n < 65536} {
        set head [binary format ccS $b1 [expr {$m | 126}] $n]
    } else {
        set head [binary format ccW $b1 [expr {$m | 127}] $n]
    }
    if {!$mask} {return $head$data}
    set key [Random 4]
    return $head$key[Mask $key $data]
}

# The bytes of data XOR the 4 bytes of key, repeated.
proc ::ztcl::websocket::Mask {key data} {
    binary scan $key cu4 k
    set n [string length $data]
    binary scan $data cu* bytes
    set out {}
    set i 0
    foreach b $bytes {
        lappend out [expr {$b ^ [lindex $k [expr {$i & 3}]]}]
        incr i
    }
    return [binary format c* $out]
}

# N unpredictable bytes of the system. The command needs the capability
# socket, which the package needs too. The generator of expr has a fixed
# seed with no capability random, so it must not give a key or a mask.
proc ::ztcl::websocket::Random {n} {
    return [::ztcl::socket::entropy $n]
}

# Takes the whole frames from the buffer of a connection, and returns
# them as a list of {fin opcode payload}. A frame that is not whole yet
# stays in the buffer. need is then the size of the buffer that has the
# whole frame, so that Readable reads a long frame with no work on each
# part of it.
proc ::ztcl::websocket::Frames {tok} {
    upvar #0 $tok s
    set out {}
    set s(need) 0
    while 1 {
        set buf $s(buf)
        set have [string length $buf]
        if {$have < 2} break
        binary scan $buf cucu b1 b2
        set fin [expr {($b1 & 0x80) != 0}]
        set opcode [expr {$b1 & 0x0f}]
        set masked [expr {($b2 & 0x80) != 0}]
        set n [expr {$b2 & 0x7f}]
        set at 2
        if {$n == 126} {
            if {$have < 4} break
            binary scan $buf @2Su n
            set at 4
        } elseif {$n == 127} {
            if {$have < 10} break
            binary scan $buf @2Wu n
            set at 10
        }
        if {$b1 & 0x70} {
            Fail $tok 1002 "a frame has a reserved bit"
            return $out
        }
        if {$opcode >= 8 && ($n > 125 || !$fin)} {
            Fail $tok 1002 "a control frame is a fragment or has more than 125 bytes"
            return $out
        }
        if {$n > $s(maxframe)} {
            Fail $tok 1009 "a frame of $n bytes is larger than the limit of $s(maxframe)"
            return $out
        }
        if {$masked == ($s(role) eq "client")} {
            Fail $tok 1002 [expr {$masked ? "a server sent a masked frame" : "a client sent a frame with no mask"}]
            return $out
        }
        set key ""
        if {$masked} {
            if {$have < $at + 4} break
            set key [string range $buf $at [expr {$at + 3}]]
            incr at 4
        }
        if {$have < $at + $n} {
            set s(need) [expr {$at + $n}]
            break
        }
        set payload [string range $buf $at [expr {$at + $n - 1}]]
        if {$masked} {set payload [Mask $key $payload]}
        set s(buf) [string range $buf [expr {$at + $n}] end]
        lappend out [list $fin $opcode $payload]
    }
    return $out
}

# ---- Events -----------------------------------------------------------

# The readable event of a connection.
proc ::ztcl::websocket::Readable {tok} {
    upvar #0 $tok s
    # A part of the data at a time, so that the limit of the queue holds.
    # The rest gives the next readable event.
    if {[catch {read $s(sock) 262144} data]} {
        Closed $tok 1006 "read: $data"
        return
    }
    append s(buf) $data
    set frames {}
    if {[string length $s(buf)] >= $s(need)} {set frames [Frames $tok]}
    foreach f $frames {
        if {$s(state) eq "closed"} return
        lassign $f fin opcode payload
        switch -- $opcode {
            0 {
                if {$s(parttype) eq ""} {Fail $tok 1002 "a continuation frame with no start"; return}
                append s(part) $payload
                if {[string length $s(part)] > $s(maxmessage)} {Fail $tok 1009 "a message is larger than the limit of $s(maxmessage)"; return}
                if {$fin} {Message $tok $s(parttype) $s(part); set s(part) ""; set s(parttype) ""}
            }
            1 - 2 {
                if {$s(parttype) ne ""} {Fail $tok 1002 "a new message starts before the end of a fragmented one"; return}
                set type [expr {$opcode == 1 ? "text" : "binary"}]
                if {[string length $payload] > $s(maxmessage)} {Fail $tok 1009 "a message is larger than the limit of $s(maxmessage)"; return}
                if {$fin} {Message $tok $type $payload} else {set s(parttype) $type; set s(part) $payload}
            }
            8 {
                set code 1005
                set reason ""
                if {[string length $payload] >= 2} {
                    binary scan $payload Su code
                    if {![Utf8 [string range $payload 2 end] reason]} {
                        set code 1007
                        set reason "the close reason is not valid UTF-8"
                    }
                }
                if {$s(state) eq "open"} {
                    catch {Write $tok [Frame 8 [expr {$code == 1005 ? "" : [binary format S $code]}] [expr {$s(role) eq "client"}]]}
                }
                Closed $tok $code $reason
                return
            }
            9 {
                # A peer that sends pings and reads no pong gets no more
                # of them, so the output cannot fill the memory.
                catch {
                    if {[chan pending output $s(sock)] < 65536} {
                        Write $tok [Frame 10 $payload [expr {$s(role) eq "client"}]]
                    }
                }
            }
            10 {}
            default {Fail $tok 1002 "an unknown opcode $opcode"; return}
        }
    }
    # Frames closes the connection itself for a frame over the limit.
    if {$s(state) ne "closed" && [eof $s(sock)]} {Closed $tok 1006 "the connection ended with no close frame"}
}

# Decodes UTF-8 into the variable VAR. Gives 0 for bytes that are not
# valid. Tcl 9 raises an error for them. Tcl 8.6 takes each such byte as
# a character, so the bytes of the result differ from the input.
proc ::ztcl::websocket::Utf8 {bytes var} {
    upvar 1 $var text
    if {[catch {
        set out [encoding convertfrom utf-8 $bytes]
        set same [expr {[encoding convertto utf-8 $out] eq $bytes}]
    }] || !$same} {return 0}
    set text $out
    return 1
}

proc ::ztcl::websocket::Message {tok type data} {
    upvar #0 $tok s
    if {$type eq "text" && ![Utf8 $data data]} {
        Fail $tok 1007 "a text message is not valid UTF-8"
        return
    }
    # close waits for the peer only: no command reads this message.
    if {[info exists s(ended)]} return
    if {$s(onmessage) ne ""} {
        after 0 [list ::ztcl::websocket::Deliver $tok $s(onmessage) $type $data]
    } else {
        lappend s(queue) [list $type $data]
        incr s(queued) [Cost $data]
        set s(wake) 1
        if {$s(queued) > $s(maxmessage) && !$s(paused)} {
            set s(paused) 1
            fileevent $s(sock) readable {}
        }
    }
}

# The size of a message in the queue: its characters, and 64 for the
# list, so that empty messages count too.
proc ::ztcl::websocket::Cost {data} {
    return [expr {[string length $data] + 64}]
}

# Reads the socket again after the queue was over its limit.
proc ::ztcl::websocket::Resume {tok} {
    upvar #0 $tok s
    if {!$s(paused)} return
    set s(paused) 0
    if {$s(state) in {open closing}} {
        fileevent $s(sock) readable [list ::ztcl::websocket::Readable $tok]
    }
}

# Gives a message to an -onmessage script from the event loop. The
# script can close the token between the message and this event, and then
# no message comes: s(ended) is set while close waits for the peer.
proc ::ztcl::websocket::Deliver {tok script type data} {
    upvar #0 $tok s
    if {![info exists s(state)] || [info exists s(ended)]} return
    uplevel #0 [list {*}$script $tok $type $data]
}

proc ::ztcl::websocket::Fail {tok code why} {
    upvar #0 $tok s
    # An endpoint sends one close frame, and close has sent it in the
    # state closing.
    if {$s(state) eq "open"} {
        catch {Write $tok [Frame 8 [binary format S $code]$why [expr {$s(role) eq "client"}]]}
    }
    Closed $tok $code $why
}

proc ::ztcl::websocket::Closed {tok code reason} {
    upvar #0 $tok s
    if {$s(state) eq "closed"} return
    set s(state) closed
    set s(code) $code
    set s(reason) $reason
    catch {fileevent $s(sock) readable {}}
    catch {::close $s(sock)}
    if {$s(onmessage) ne ""} {
        after 0 [list ::ztcl::websocket::Deliver $tok $s(onmessage) close [list $code $reason]]
    } else {
        lappend s(queue) [list close [list $code $reason]]
        set s(wake) 1
    }
}

proc ::ztcl::websocket::Write {tok bytes} {
    upvar #0 $tok s
    puts -nonewline $s(sock) $bytes
    flush $s(sock)
}

proc ::ztcl::websocket::New {sock role opts} {
    variable count
    set tok ::ztcl::websocket::ws[incr count]
    upvar #0 $tok s
    array set s {buf {} need 0 part {} parttype {} queue {} queued 0 paused 0 wake 0 state open code {} reason {}}
    set s(sock) $sock
    set s(role) $role
    set s(maxframe) [dict get $opts -maxframe]
    set s(maxmessage) [dict get $opts -maxmessage]
    set s(onmessage) [dict get $opts -onmessage]
    fconfigure $sock -translation binary -blocking 0 -buffering none
    fileevent $sock readable [list ::ztcl::websocket::Readable $tok]
    return $tok
}

proc ::ztcl::websocket::Options {args defaults} {
    set opts $defaults
    if {[llength $args] & 1} {
        return -code error -errorcode {ZTCL WEBSOCKET OPTION} "missing value for option \"[lindex $args end]\""
    }
    foreach {k v} $args {
        if {![dict exists $defaults $k]} {
            return -code error -errorcode {ZTCL WEBSOCKET OPTION} "bad option \"$k\": must be [join [dict keys $defaults] {, }]"
        }
        dict set opts $k $v
    }
    return $opts
}

# The readable handler of Head: one call for each fileevent.
proc ::ztcl::websocket::Ready {sock} {
    fileevent $sock readable {}
    set ::ztcl::websocket::wait($sock) 1
}

# Reads the header lines of a handshake, up to the empty line, from a
# blocking socket, with a timeout in milliseconds. Gives the first line
# and a dict of the headers, with lower case names.
proc ::ztcl::websocket::Head {sock timeout what} {
    set end [expr {[clock milliseconds] + $timeout}]
    fconfigure $sock -blocking 0 -translation crlf
    set lines {}
    while 1 {
        set n [gets $sock line]
        if {$n < 0} {
            if {[eof $sock]} {return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "$what: the connection ended"}
            if {[chan pending input $sock] > 65536} {return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "$what: a header line is too long"}
            if {[clock milliseconds] > $end} {return -code error -errorcode {ZTCL WEBSOCKET TIMEOUT} "$what: no answer in $timeout ms"}
            # Wait in the event loop, so that a server in the same
            # interpreter can answer. The handler removes itself: the
            # socket stays readable until this loop reads it, so a
            # handler that stays makes an update above this vwait (a
            # coroutine that runs in this event loop) run forever.
            variable wait
            set wait($sock) 0
            fileevent $sock readable [list ::ztcl::websocket::Ready $sock]
            set id [after 50 [list set ::ztcl::websocket::wait($sock) 2]]
            vwait ::ztcl::websocket::wait($sock)
            after cancel $id
            fileevent $sock readable {}
            unset wait($sock)
            continue
        }
        if {$n > 65536} {return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "$what: a header line is too long"}
        if {$line eq ""} break
        lappend lines $line
        if {[llength $lines] > 100} {return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "$what: too many header lines"}
    }
    return [Lines $lines]
}

# The first line of a handshake and the dict of its headers.
proc ::ztcl::websocket::Lines {lines} {
    set heads [dict create]
    foreach l [lrange $lines 1 end] {
        set i [string first : $l]
        if {$i > 0} {dict set heads [string tolower [string trim [string range $l 0 [expr {$i - 1}]]]] [string trim [string range $l [expr {$i + 1}] end]]}
    }
    return [list [lindex $lines 0] $heads]
}

proc ::ztcl::websocket::Accept {key} {
    variable guid
    return [binary encode base64 [::ztcl::crypto hash sha1 $key$guid]]
}

# ---- Commands ---------------------------------------------------------

# ztcl::websocket connect URL ?-timeout MS? ?-headers DICT?
#     ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT?
proc ::ztcl::websocket::connect {url args} {
    set o [Options $args {-timeout 10000 -headers {} -maxframe 16777216 -maxmessage 67108864 -onmessage {}}]
    if {![regexp {^(wss?)://([^/:]+|\[[^\]]+\])(?::(\d+))?(/.*)?$} $url - scheme host port path]} {
        return -code error -errorcode {ZTCL WEBSOCKET URL} "bad URL \"$url\": must be ws://HOST?:PORT?/PATH or wss://..."
    }
    # CR, LF, and other control characters would end the request line or
    # add headers and requests: the host and the path go in the request.
    if {[regexp {[\x00-\x1f\x7f]} $url]} {
        return -code error -errorcode {ZTCL WEBSOCKET URL} "bad URL: it has a control character"
    }
    dict for {k v} [dict get $o -headers] {
        if {$k eq "" || [regexp {[\x00-\x1f\x7f:]} $k] || [regexp {[\x00-\x1f\x7f]} $v]} {
            return -code error -errorcode {ZTCL WEBSOCKET OPTION} "bad header \"[string map {\r {\r} \n {\n}} $k]\": a name or a value has a control character"
        }
    }
    set host [string trim $host {[]}]
    if {$port eq ""} {set port [expr {$scheme eq "wss" ? 443 : 80}]}
    if {$path eq ""} {set path /}
    if {$scheme eq "wss"} {
        package require tls
        set sock [::tls::socket -servername $host $host $port]
    } else {
        set sock [socket $host $port]
    }
    if {[catch {
        set key [binary encode base64 [Random 16]]
        set hostline [expr {$port == ($scheme eq "wss" ? 443 : 80) ? $host : "$host:$port"}]
        fconfigure $sock -translation crlf -blocking 1
        puts $sock "GET $path HTTP/1.1"
        puts $sock "Host: $hostline"
        puts $sock "Upgrade: websocket"
        puts $sock "Connection: Upgrade"
        puts $sock "Sec-WebSocket-Key: $key"
        puts $sock "Sec-WebSocket-Version: 13"
        dict for {k v} [dict get $o -headers] {puts $sock "$k: $v"}
        puts $sock ""
        flush $sock
        lassign [Head $sock [dict get $o -timeout] "the handshake of $url"] status heads
        if {![regexp {^HTTP/1\.1 101} $status]} {
            return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "the handshake of $url: the server answered \"$status\""
        }
        if {![dict exists $heads sec-websocket-accept] || [dict get $heads sec-websocket-accept] ne [Accept $key]} {
            return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "the handshake of $url: a wrong Sec-WebSocket-Accept"
        }
    } msg opts]} {
        catch {::close $sock}
        return -options $opts $msg
    }
    return [New $sock client $o]
}

# ztcl::websocket server PORT COMMAND ?-host HOST? ?-maxframe N?
#     ?-maxmessage N? ?-onmessage SCRIPT? ?-timeout MS? ?-origin LIST?
# Listens on PORT (0 for a free port), and calls COMMAND with the token
# of each new connection. Gives the server socket; fconfigure -sockname
# of it gives the port.
proc ::ztcl::websocket::server {port command args} {
    set o [Options $args {-host 127.0.0.1 -maxframe 16777216 -maxmessage 67108864 -onmessage {} -timeout 10000 -origin {}}]
    return [socket -server [list ::ztcl::websocket::Incoming $command $o] -myaddr [dict get $o -host] $port]
}

# The handshake of a new connection runs from the readable events of its
# socket, with a timer for -timeout. A line has 65,536 bytes at most, and
# there are 100 lines at most. The handshake must not wait in a nested event
# loop: a vwait of the script below that loop could not return until this
# client sends its request. heads(SOCK) has the id of the timer and the
# lines so far.
proc ::ztcl::websocket::Incoming {command o sock addr port} {
    variable heads
    fconfigure $sock -blocking 0 -translation crlf
    set heads($sock) [list [after [dict get $o -timeout] [list ::ztcl::websocket::Drop $sock]]]
    fileevent $sock readable [list ::ztcl::websocket::HeadLine $command $o $sock]
}

# Ends a handshake with no answer.
proc ::ztcl::websocket::Drop {sock} {
    variable heads
    after cancel [lindex $heads($sock) 0]
    unset heads($sock)
    catch {::close $sock}
}

# The readable event of a handshake: takes the lines up to the empty line.
proc ::ztcl::websocket::HeadLine {command o sock} {
    variable heads
    while 1 {
        if {[catch {gets $sock line} n] || ($n < 0 && [eof $sock]) || [llength $heads($sock)] > 101} {
            Drop $sock
            return
        }
        if {$n < 0} {
            if {[chan pending input $sock] > 65536} {Drop $sock}
            return
        }
        if {$n > 65536} {
            Drop $sock
            return
        }
        if {$line eq ""} break
        lappend heads($sock) $line
    }
    set lines [lrange $heads($sock) 1 end]
    after cancel [lindex $heads($sock) 0]
    unset heads($sock)
    fileevent $sock readable {}
    Serve $command $o $sock $lines
}

# Answers the request of a client, and gives the new token to COMMAND.
proc ::ztcl::websocket::Serve {command o sock lines} {
    if {[catch {
        lassign [Lines $lines] request heads
        if {![regexp {^GET \S+ HTTP/1\.1$} $request] || ![dict exists $heads sec-websocket-key]
                || [string tolower [dict get $heads upgrade]] ne "websocket"} {
            fconfigure $sock -blocking 1
            puts $sock "HTTP/1.1 400 Bad Request"
            puts $sock "Content-Length: 0"
            puts $sock ""
            flush $sock
            ::close $sock
            return
        }
        if {![OriginOk $heads [dict get $o -origin]]} {
            Forbid $sock
            return
        }
        Switch $sock [dict get $heads sec-websocket-key]
    }]} {
        catch {::close $sock}
        return
    }
    set tok [New $sock server $o]
    after 0 [list {*}$command $tok]
}

# True when the headers have no Origin (a native client), when LIST is
# empty (no check), or when the Origin is in LIST. A browser sends the
# Origin of the page, so a page of another site is refused.
proc ::ztcl::websocket::OriginOk {heads list} {
    if {$list eq "" || ![dict exists $heads origin]} {return 1}
    set o [string tolower [dict get $heads origin]]
    foreach a $list {
        if {[string tolower $a] eq $o} {return 1}
    }
    return 0
}

# Answers 403 and closes the socket.
proc ::ztcl::websocket::Forbid {sock} {
    catch {
        fconfigure $sock -blocking 1 -translation crlf
        puts $sock "HTTP/1.1 403 Forbidden"
        puts $sock "Content-Length: 0"
        puts $sock "Connection: close"
        puts $sock ""
        flush $sock
    }
    catch {::close $sock}
}

# ztcl::websocket accept SOCK HEADERS ?-maxframe N? ?-maxmessage N?
#     ?-onmessage SCRIPT? ?-origin LIST?
# Takes over a socket that a server of the script accepted and that
# sent a request with "Upgrade: websocket": an HTTP server reads the
# request line and the headers, routes the path, and gives the socket
# and the dict of the headers here. The command checks the headers,
# sends the answer 101 with Sec-WebSocket-Accept, and gives the token
# of a server connection. Headers that do not ask for a WebSocket give
# the error ZTCL WEBSOCKET HANDSHAKE and leave the socket open, so the
# caller can answer 400 and close it.
proc ::ztcl::websocket::accept {sock headers args} {
    set o [Options $args {-maxframe 16777216 -maxmessage 67108864 -onmessage {} -origin {}}]
    if {[llength $headers] & 1} {
        return -code error -errorcode {ZTCL WEBSOCKET OPTION} "the headers are not a dict: \"$headers\""
    }
    set heads [dict create]
    foreach {k v} $headers {dict set heads [string tolower $k] $v}
    if {![dict exists $heads upgrade] || [string tolower [dict get $heads upgrade]] ne "websocket"} {
        return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "the request does not ask for a WebSocket: no header \"Upgrade: websocket\""
    }
    if {![dict exists $heads sec-websocket-key]} {
        return -code error -errorcode {ZTCL WEBSOCKET HANDSHAKE} "the request has no header Sec-WebSocket-Key"
    }
    if {![OriginOk $heads [dict get $o -origin]]} {
        Forbid $sock
        return -code error -errorcode {ZTCL WEBSOCKET ORIGIN} "the Origin \"[dict get $heads origin]\" is not in -origin: the request got 403 and the socket is closed"
    }
    Switch $sock [dict get $heads sec-websocket-key]
    return [New $sock server $o]
}

# Sends the answer 101 of a server to the key of a client.
proc ::ztcl::websocket::Switch {sock key} {
    fconfigure $sock -blocking 1 -translation crlf
    puts $sock "HTTP/1.1 101 Switching Protocols"
    puts $sock "Upgrade: websocket"
    puts $sock "Connection: Upgrade"
    puts $sock "Sec-WebSocket-Accept: [Accept $key]"
    puts $sock ""
    flush $sock
}

# ztcl::websocket send TOKEN ?text|binary? DATA
proc ::ztcl::websocket::send {tok args} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    switch [llength $args] {
        1 {set type text; set data [lindex $args 0]}
        2 {lassign $args type data}
        default {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::websocket send token ?text|binary? data\""}
    }
    if {$s(state) ne "open"} {return -code error -errorcode {ZTCL WEBSOCKET CLOSED} "the connection is closed: $s(code) $s(reason)"}
    switch -- $type {
        text {Write $tok [Frame 1 [encoding convertto utf-8 $data] [expr {$s(role) eq "client"}]]}
        binary {Write $tok [Frame 2 $data [expr {$s(role) eq "client"}]]}
        default {return -code error -errorcode {ZTCL WEBSOCKET TYPE} "bad type \"$type\": must be text or binary"}
    }
    return
}

# ztcl::websocket recv TOKEN ?-timeout MS?
# Gives the next message as {text DATA}, {binary DATA}, or
# {close {CODE REASON}}. A timeout is an error.
proc ::ztcl::websocket::recv {tok args} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    set o [Options $args {-timeout 10000}]
    if {$s(onmessage) ne ""} {return -code error -errorcode {ZTCL WEBSOCKET MODE} "the connection has -onmessage"}
    if {![llength $s(queue)]} {
        set s(wake) 0
        set id [after [dict get $o -timeout] [list set ${tok}(wake) timeout]]
        vwait ${tok}(wake)
        after cancel $id
        # A script closed the token during the wait.
        if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
        if {![llength $s(queue)]} {
            return -code error -errorcode {ZTCL WEBSOCKET TIMEOUT} "no message in [dict get $o -timeout] ms"
        }
    }
    set m [lindex $s(queue) 0]
    set s(queue) [lrange $s(queue) 1 end]
    if {[lindex $m 0] ne "close"} {incr s(queued) -[Cost [lindex $m 1]]}
    if {$s(queued) <= $s(maxmessage)} {Resume $tok}
    return $m
}

# ztcl::websocket ping TOKEN ?DATA?
proc ::ztcl::websocket::ping {tok {data ""}} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    if {[string length $data] > 125} {return -code error -errorcode {ZTCL WEBSOCKET PING} "a ping has 125 bytes at most"}
    if {$s(state) ne "open"} {return -code error -errorcode {ZTCL WEBSOCKET CLOSED} "the connection is closed"}
    Write $tok [Frame 9 $data [expr {$s(role) eq "client"}]]
}

# ztcl::websocket close TOKEN ?CODE? ?REASON?
# Sends a close frame, waits up to 1 s for the close of the peer, and
# frees the token.
proc ::ztcl::websocket::close {tok {code 1000} {reason ""}} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    set reason [encoding convertto utf-8 $reason]
    if {[string length $reason] > 123} {return -code error -errorcode {ZTCL WEBSOCKET REASON} "a close reason has 123 bytes at most"}
    set s(ended) 1
    set sock $s(sock)
    if {$s(state) eq "open"} {
        set s(state) closing
        # The close frame of the peer comes after the messages.
        Resume $tok
        catch {Write $tok [Frame 8 [binary format S $code]$reason [expr {$s(role) eq "client"}]]}
        set id [after 1000 [list set ${tok}(state) closed]]
        # A second close can free the token during this wait.
        while {[info exists s(state)] && $s(state) ne "closed"} {vwait ${tok}(state)}
        after cancel $id
    }
    catch {::close $sock}
    unset -nocomplain s
    return
}

# ztcl::websocket onmessage TOKEN ?SCRIPT?
# The script gets the token, the type (text, binary, or close), and the
# data. With no script, gives the script.
proc ::ztcl::websocket::onmessage {tok args} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::websocket onmessage token ?script?\""}
    if {![llength $args]} {return $s(onmessage)}
    set s(onmessage) [lindex $args 0]
    foreach m $s(queue) {after 0 [list ::ztcl::websocket::Deliver $tok $s(onmessage) {*}$m]}
    set s(queue) {}
    set s(queued) 0
    Resume $tok
    return
}

# ztcl::websocket state TOKEN
# Gives open, closing, or closed, and the code and reason of a close.
proc ::ztcl::websocket::state {tok} {
    upvar #0 $tok s
    if {![info exists s(state)]} {return -code error -errorcode {ZTCL WEBSOCKET TOKEN} "no connection \"$tok\""}
    return [list $s(state) $s(code) $s(reason)]
}

package provide ztcl::websocket 1.0
