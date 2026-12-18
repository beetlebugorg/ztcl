# The module ztcl::ai (ztcl#2531): a client of the Messages API of Claude.
# docs/modules/ai.md has the commands. `send` posts one request and gives
# the text of the reply. `stream` asks for server-sent events and calls a
# command with each piece of text as it comes, from `fileevent`.
#
# The key goes only into the header of the request: no error, result, or
# variable of the namespace has it. Each error is new, with no trace of
# the calls inside the module.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::json

namespace eval ::ztcl::ai {
    variable url https://api.anthropic.com/v1/messages
    variable model claude-opus-5-5
    variable version 2023-06-01
    # The open streams: id -> dict.
    variable streams {}
    variable next 0
    namespace export send stream cancel models
    namespace ensemble create
}

# Throws a new error, with no trace of the module.
proc ::ztcl::ai::fail {code msg} {
    return -code error -level 2 -errorcode [linsert $code 0 AI] -errorinfo $msg $msg
}

# The options of a call. Gives a dict with the options and `messages`.
proc ::ztcl::ai::options {name args} {
    variable model
    variable url
    set o [dict create -key {} -model $model -system {} -max 1024 -url $url]
    if {$name eq "stream"} {dict set o -command {}}
    set usage "wrong # args: should be \"ztcl::ai::$name -key KEY ?-option value ...? MESSAGES\""
    if {[llength $args] % 2 == 0} {fail USAGE $usage}
    set messages [lindex $args end]
    foreach {k v} [lrange $args 0 end-1] {
        if {![dict exists $o $k]} {
            fail USAGE "bad option \"$k\": must be [join [lsort [dict keys $o]] {, }]"
        }
        dict set o $k $v
    }
    if {[dict get $o -key] eq ""} {fail USAGE "ztcl::ai::$name needs -key"}
    if {[regexp {[\x00-\x1f\x7f]} [dict get $o -key]]} {fail USAGE "the key has a control character"}
    if {[regexp {[\x00-\x1f\x7f ]} [dict get $o -model]] || [dict get $o -model] eq ""} {
        fail USAGE "bad model \"[dict get $o -model]\""
    }
    if {![string is entier -strict [dict get $o -max]] || [dict get $o -max] < 1} {
        fail USAGE "expected a positive integer for -max but got \"[dict get $o -max]\""
    }
    if {$name eq "stream" && [dict get $o -command] eq ""} {fail USAGE "ztcl::ai::stream needs -command"}
    if {[catch {llength $messages} n] || $n == 0} {fail USAGE "MESSAGES needs a list of {role content}"}
    foreach m $messages {
        if {[catch {llength $m} n] || $n != 2 || [lindex $m 0] ni {user assistant}} {
            fail USAGE "bad message \"$m\": must be {user TEXT} or {assistant TEXT}"
        }
    }
    dict set o messages $messages
    return $o
}

# The JSON body of a request.
proc ::ztcl::ai::body {o stream} {
    set ms {}
    foreach m [dict get $o messages] {
        lappend ms [ztcl::json object role [ztcl::json string [lindex $m 0]] content [ztcl::json string [lindex $m 1]]]
    }
    set fields [list model [ztcl::json string [dict get $o -model]] max_tokens [ztcl::json number [dict get $o -max]]]
    if {[dict get $o -system] ne ""} {lappend fields system [ztcl::json string [dict get $o -system]]}
    if {$stream} {lappend fields stream [ztcl::json bool 1]}
    lappend fields messages [ztcl::json array {*}$ms]
    return [ztcl::json object {*}$fields]
}

# Opens the connection and sends the request. Gives the channel.
proc ::ztcl::ai::open_request {o stream {get {}}} {
    variable version
    if {![regexp {^(https?)://([^/:]+)(?::([0-9]+))?(/.*)?$} [dict get $o -url] -> scheme host port path]} {
        fail USAGE "bad url \"[dict get $o -url]\""
    }
    if {$path eq ""} {set path /}
    # A GET of the models goes to the folder of the URL of the messages.
    if {$get ne ""} {set path [string range $path 0 [string last / $path]]$get}
    if {$scheme eq "https"} {
        if {$port eq ""} {set port 443}
        if {[catch {package require ztcl::tls}]} {fail NET "an https url needs the module ztcl::tls"}
        if {[catch {ztcl::tls socket -servername $host $host $port} s]} {fail NET $s}
    } else {
        if {$port eq ""} {set port 80}
        if {[catch {socket $host $port} s]} {fail NET $s}
    }
    if {$get ne ""} {
        set data ""
        set req "GET $path HTTP/1.1\r\nHost: $host\r\n"
    } else {
        set data [encoding convertto utf-8 [body $o $stream]]
        set req "POST $path HTTP/1.1\r\nHost: $host\r\ncontent-type: application/json\r\n"
    }
    append req "anthropic-version: $version\r\nx-api-key: [dict get $o -key]\r\n"
    if {$stream} {append req "accept: text/event-stream\r\n"}
    if {$get eq ""} {append req "Content-Length: [string length $data]\r\n"}
    append req "Connection: close\r\n\r\n"
    if {[catch {
        fconfigure $s -translation binary
        puts -nonewline $s $req$data
        flush $s
    } msg]} {
        catch {close $s}
        fail NET $msg
    }
    return $s
}

# The status and the headers of a response in TEXT, the bytes before the
# empty line. Gives {status chunked length}.
proc ::ztcl::ai::head {text} {
    set lines [split [string map {\r {}} $text] \n]
    if {![regexp {^HTTP/1\.[01] ([0-9]{3})} [lindex $lines 0] -> status]} {
        fail PROTOCOL "the server gave no HTTP status line"
    }
    set chunked 0
    set length -1
    foreach line [lrange $lines 1 end] {
        if {[regexp -nocase {^content-length:\s*([0-9]+)} $line -> n]} {set length $n}
        if {[regexp -nocase {^transfer-encoding:\s*chunked} $line]} {set chunked 1}
    }
    return [list $status $chunked $length]
}

# The error of a response that is not 200: {AI HTTP status type message}.
proc ::ztcl::ai::http_error {status body} {
    set type ""
    set msg [string range $body 0 199]
    if {![catch {ztcl::json get $body error type} t]} {set type $t}
    if {![catch {ztcl::json get $body error message} m]} {set msg $m}
    if {$msg eq ""} {set msg "HTTP $status"}
    fail [list HTTP $status $type $msg] $msg
}

# The text of the blocks of type text of a reply.
proc ::ztcl::ai::reply_text {body} {
    if {[catch {ztcl::json parse -null {} $body} d] || [catch {dict get $d content} blocks]} {
        fail PROTOCOL "the reply is not a message"
    }
    set out ""
    foreach b $blocks {
        if {[dict exists $b type] && [dict get $b type] eq "text"} {append out [dict get $b text]}
    }
    return $out
}

# Sends MESSAGES and gives the text of the reply.
proc ::ztcl::ai::send {args} {
    set o [options send {*}$args]
    return [reply_text [response [open_request $o 0]]]
}

# Gives the ids of the models that the key can use, in the order of the API.
proc ::ztcl::ai::models {args} {
    variable url
    set o [dict create -key {} -url $url]
    foreach {k v} $args {
        if {![dict exists $o $k]} {fail USAGE "bad option \"$k\": must be -key, -url"}
        dict set o $k $v
    }
    if {[llength $args] % 2} {fail USAGE "wrong # args: should be \"ztcl::ai::models -key KEY ?-url URL?\""}
    if {[dict get $o -key] eq ""} {fail USAGE "ztcl::ai::models needs -key"}
    if {[regexp {[\x00-\x1f\x7f]} [dict get $o -key]]} {fail USAGE "the key has a control character"}
    set ids {}
    set after ""
    # The pages: at most 100 of them, so a server that always has more ends.
    for {set n 0} {$n < 100} {incr n} {
        set q models?limit=1000
        if {$after ne ""} {append q &after_id=[string map {% %25 & %26 # %23 { } %20} $after]}
        set body [response [open_request $o 0 $q]]
        if {[catch {ztcl::json parse -null {} $body} d] || [catch {dict get $d data} data]} {
            fail PROTOCOL "the reply is not a list of models"
        }
        foreach m $data {lappend ids [dict get $m id]}
        if {![dict exists $d has_more] || ![string is true -strict [dict get $d has_more]] || ![dict exists $d last_id]} break
        set after [dict get $d last_id]
    }
    return $ids
}

# Reads the response of channel S and closes it. Gives the body; a status
# other than 200 is an error.
proc ::ztcl::ai::response {s} {
    try {
        if {[catch {
            set h ""
            while {[gets $s line] >= 0} {
                if {[string trimright $line \r] eq ""} break
                append h $line\n
            }
            lassign [head $h] status chunked length
            if {$chunked} {
                set raw ""
                while {1} {
                    set size [expr {"0x[string trim [gets $s]]"}]
                    if {$size == 0} break
                    append raw [read $s $size]
                    gets $s
                }
            } elseif {$length >= 0} {
                set raw [read $s $length]
            } else {
                set raw [read $s]
            }
        } msg opts]} {
            if {[lindex [dict get $opts -errorcode] 0] eq "AI"} {return -options $opts $msg}
            fail NET $msg
        }
    } on error {msg opts} {
        fail [lrange [dict get $opts -errorcode] 1 end] $msg
    } finally {
        catch {close $s}
    }
    set body [encoding convertfrom utf-8 $raw]
    if {$status != 200} {http_error $status $body}
    return $body
}

# Starts a request with a reply of server-sent events. COMMAND gets
# `text CHUNK` for each piece, then `done TEXT` with all of the text, or
# `error ERRORCODE MESSAGE`. Gives the id of the stream.
proc ::ztcl::ai::stream {args} {
    variable streams
    variable next
    set o [options stream {*}$args]
    set s [open_request $o 1]
    set id ai[incr next]
    dict set streams $id [dict create chan $s command [dict get $o -command] raw "" \
        state head status 0 chunked 0 left -1 data "" text "" ended 0]
    fconfigure $s -blocking 0
    fileevent $s readable [list ::ztcl::ai::readable $id]
    return $id
}

# Ends stream ID with no more calls of its command.
proc ::ztcl::ai::cancel {id} {
    variable streams
    if {![dict exists $streams $id]} {fail USAGE "no stream \"$id\""}
    catch {close [dict get $streams $id chan]}
    dict unset streams $id
    return
}

# Closes stream ID and calls its command with WORDS.
proc ::ztcl::ai::finish {id args} {
    variable streams
    set st [dict get $streams $id]
    catch {close [dict get $st chan]}
    dict unset streams $id
    uplevel #0 [list {*}[dict get $st command] {*}$args]
}

proc ::ztcl::ai::readable {id} {
    variable streams
    if {![dict exists $streams $id]} return
    set st [dict get $streams $id]
    set s [dict get $st chan]
    if {[catch {read $s} bytes]} {
        finish $id error {AI NET} $bytes
        return
    }
    dict append st raw $bytes
    set eof [eof $s]
    if {[catch {step st $eof} msg opts]} {
        set code [dict get $opts -errorcode]
        if {[lindex $code 0] ne "AI"} {set code {AI PROTOCOL}}
        dict set streams $id $st
        finish $id error $code $msg
        return
    }
    dict set streams $id $st
    set pieces [dict get $st pieces]
    dict set streams $id pieces {}
    foreach p $pieces {
        if {![dict exists $streams $id]} return
        uplevel #0 [list {*}[dict get $st command] text $p]
    }
    if {![dict exists $streams $id]} return
    if {[dict get $st ended]} {
        finish $id done [dict get $st text]
    } elseif {$eof} {
        finish $id error {AI NET} "the connection closed before the end of the reply"
    }
}

# Reads the new bytes of the stream in the variable STV: the head, the
# chunks, and the events. Puts the new text in `pieces`.
proc ::ztcl::ai::step {stv eof} {
    upvar 1 $stv st
    dict set st pieces {}
    if {[dict get $st state] eq "head"} {
        set raw [dict get $st raw]
        set at [string first \r\n\r\n $raw]
        if {$at < 0} return
        lassign [head [string range $raw 0 $at-1]] status chunked length
        dict set st status $status
        dict set st chunked $chunked
        dict set st raw [string range $raw $at+4 end]
        dict set st state body
    }
    # The bytes of the body, with the chunks decoded.
    set raw [dict get $st raw]
    if {[dict get $st chunked]} {
        set left [dict get $st left]
        set data [dict get $st data]
        while {1} {
            if {$left < 0} {
                set at [string first \r\n $raw]
                if {$at < 0} break
                set size [string trim [string range $raw 0 $at-1]]
                regsub {;.*} $size {} size
                if {![string is xdigit -strict $size]} {fail PROTOCOL "bad chunk size"}
                set raw [string range $raw $at+2 end]
                set left [expr {"0x$size"}]
                if {$left == 0} {
                    set raw ""
                    break
                }
            }
            if {$left > 0} {
                set take [string range $raw 0 $left-1]
                append data $take
                set left [expr {$left - [string length $take]}]
                set raw [string range $raw [string length $take] end]
                if {$left > 0} break
            }
            # The end of a chunk.
            if {[string length $raw] < 2} {
                set left 0
                break
            }
            set raw [string range $raw 2 end]
            set left -1
        }
        dict set st left $left
        dict set st raw $raw
    } else {
        set data "[dict get $st data]$raw"
        dict set st raw ""
    }
    if {[dict get $st status] != 200} {
        dict set st data $data
        if {$eof} {http_error [dict get $st status] [encoding convertfrom utf-8 $data]}
        return
    }
    # The events: each ends with an empty line.
    set data [string map {\r\n \n} $data]
    while {[set at [string first \n\n $data]] >= 0} {
        set event [encoding convertfrom utf-8 [string range $data 0 $at-1]]
        set data [string range $data $at+2 end]
        set json ""
        foreach line [split $event \n] {
            if {[string match data:* $line]} {append json [string trimleft [string range $line 5 end] " "]}
        }
        if {$json eq ""} continue
        if {[catch {ztcl::json get $json type} type]} {fail PROTOCOL "bad event"}
        switch -- $type {
            content_block_delta {
                if {![catch {ztcl::json get $json delta type} dt] && $dt eq "text_delta"} {
                    set t [ztcl::json get $json delta text]
                    dict lappend st pieces $t
                    dict append st text $t
                }
            }
            message_stop {dict set st ended 1}
            error {
                set et ""
                set msg "error"
                catch {set et [ztcl::json get $json error type]}
                catch {set msg [ztcl::json get $json error message]}
                fail [list HTTP [dict get $st status] $et $msg] $msg
            }
        }
    }
    dict set st data $data
}
