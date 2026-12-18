# ztcl::ai (ztcl#2531) against a fake Messages API in a thread of this
# process, on a loopback port. No test reaches the network.
# thread-tests-flags: --allow socket,channels
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::ai

# The fake server. Each request gets the next reply of ::replies and goes
# to ::requests. A reply is {status content-type mode body}: the mode
# `plain` sends a Content-Length, and `chunked` sends each element of the
# body as a chunk, with a flush and a pause between them.
set srv [thread::create -caps {socket channels event thread} {
    set ::replies {}
    set ::requests {}
    proc accept {s addr port} {
        fconfigure $s -translation binary -blocking 1
        set line [gets $s]
        set len 0
        set hdrs {}
        while {[gets $s h] >= 0} {
            set h [string trimright $h \r]
            if {$h eq ""} break
            lappend hdrs $h
            regexp -nocase {^content-length:\s*([0-9]+)} $h -> len
        }
        set body [encoding convertfrom utf-8 [read $s $len]]
        lappend ::requests [list line $line headers $hdrs body $body]
        set ::replies [lassign $::replies reply]
        if {$reply eq ""} {set reply {500 application/json plain {{"type":"error"}}}}
        lassign $reply code type mode text
        if {$mode eq "plain"} {
            set data [encoding convertto utf-8 $text]
            puts -nonewline $s "HTTP/1.1 $code X\r\nContent-Type: $type\r\nContent-Length: [string length $data]\r\n\r\n$data"
        } else {
            puts -nonewline $s "HTTP/1.1 $code X\r\nContent-Type: $type\r\nTransfer-Encoding: chunked\r\n\r\n"
            foreach piece $text {
                set data [encoding convertto utf-8 $piece]
                # A client that cancels closes its end first.
                if {[catch {
                    puts -nonewline $s "[format %x [string length $data]]\r\n$data\r\n"
                    flush $s
                }]} break
                after 20
            }
            if {$mode eq "chunked"} {catch {puts -nonewline $s "0\r\n\r\n"}}
        }
        catch {close $s}
    }
    set ::listen [socket -server accept -myaddr 127.0.0.1 0]
    thread::wait
}]
set port [thread::send $srv {lindex [fconfigure $::listen -sockname] 2}]
set url http://127.0.0.1:$port/v1/messages
set key SECRET-KEY-123

proc script {args} {
    thread::send $::srv [list set ::replies $args]
    thread::send $::srv {set ::requests {}}
}
proc requests {} {thread::send $::srv {set ::requests}}
proc message {text} {
    list 200 application/json plain [format {{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"text","text":"%s"}],"stop_reason":"end_turn"}} $text]
}
# An event of the stream.
proc ev {type json} {return "event: $type\ndata: $json\n\n"}
proc delta {text} {ev content_block_delta [format {{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}}} $text]}

# 1. send: the text of the reply, and the request.
script [message "Hello there."]
test ai-1 {ztcl::ai::send -key $key -url $url {{user Hi}}} {Hello there.}
set req [lindex [requests] 0]
test ai-2 {string trimright [dict get $req line] \r} {POST /v1/messages HTTP/1.1}
test ai-3 {lsort [lmap h [dict get $req headers] {if {![regexp -nocase {^(x-api-key|anthropic-version|content-type): (.*)$} $h -> k v]} continue; list [string tolower $k] $v}]} \
    {{anthropic-version 2023-06-01} {content-type application/json} {x-api-key SECRET-KEY-123}}
test ai-4 {dict get $req body} {{"model":"claude-opus-5-5","max_tokens":1024,"messages":[{"role":"user","content":"Hi"}]}}

# 2. The options, the ensemble, and two blocks of text.
script [list 200 application/json plain {{"content":[{"type":"text","text":"a"},{"type":"tool_use","id":"t"},{"type":"text","text":"b"}]}}]
test ai-5 {ztcl::ai send -key $key -url $url -model m2 -system "Be brief." -max 50 {{user Q} {assistant A} {user "Q 2"}}} ab
test ai-6 {dict get [lindex [requests] 0] body} \
    {{"model":"m2","max_tokens":50,"system":"Be brief.","messages":[{"role":"user","content":"Q"},{"role":"assistant","content":"A"},{"role":"user","content":"Q 2"}]}}

# 3. An error of the API: the code has the status, the type, and the message.
script {429 application/json plain {{"type":"error","error":{"type":"rate_limit_error","message":"Slow down."}}}}
test ai-7 {list [catch {ztcl::ai::send -key $key -url $url {{user Hi}}} m o] $m [dict get $o -errorcode]} \
    {1 {Slow down.} {AI HTTP 429 rate_limit_error {Slow down.}}}
test ai-8 {string first $key [dict get $o -errorinfo]} -1

# 4. No server: an error of the network, with no key in it.
set dead [socket -server {apply {{s a p} {close $s}}} -myaddr 127.0.0.1 0]
set dport [lindex [fconfigure $dead -sockname] 2]
close $dead
test ai-9 {list [catch {ztcl::ai::send -key $key -url http://127.0.0.1:$dport/ {{user Hi}}} m o] [lrange [dict get $o -errorcode] 0 1]} {1 {AI NET}}
test ai-10 {string first $key "$m [dict get $o -errorinfo]"} -1

# 5. The usage errors.
test ai-11 {catch {ztcl::ai::send {{user Hi}}} m o; list $m [dict get $o -errorcode]} {{ztcl::ai::send needs -key} {AI USAGE}}
test ai-12 {catch {ztcl::ai::send -key k -bad 1 {{user Hi}}} m; set m} {bad option "-bad": must be -key, -max, -model, -system, -url}
test ai-13 {catch {ztcl::ai::send -key k {{robot Hi}}} m; set m} {bad message "robot Hi": must be {user TEXT} or {assistant TEXT}}
test ai-14 {catch {ztcl::ai::send -key "a\nb" {{user Hi}}} m; set m} {the key has a control character}
test ai-15 {catch {ztcl::ai::send -key k -max 0 {{user Hi}}} m; set m} {expected a positive integer for -max but got "0"}
test ai-16 {catch {ztcl::ai::stream -key k {{user Hi}}} m; set m} {ztcl::ai::stream needs -command}

# 6. stream: each piece of text as it comes, then all of it. The events
# split across the chunks.
proc got {args} {lappend ::got $args; if {[lindex $args 0] ne "text"} {set ::end 1}}
set body [list "[ev message_start {{"type":"message_start"}}][delta "Hel"]" "[delta "lo, "][string range [delta "wörld"] 0 20]" \
    "[string range [delta "wörld"] 21 end][ev message_stop {{"type":"message_stop"}}]"]
script [list 200 text/event-stream chunked $body]
set ::got {}
set id [ztcl::ai::stream -key $key -url $url -command got {{user Hi}}]
vwait ::end
test ai-17 {set ::got} {{text Hel} {text {lo, }} {text wörld} {done {Hello, wörld}}}
test ai-18 {regexp {"stream":true} [dict get [lindex [requests] 0] body]} 1
test ai-19 {string match ai* $id} 1

# 7. An error event in the stream, and a stream that ends too soon.
script [list 200 text/event-stream chunked [list "[delta a][ev error {{"type":"error","error":{"type":"overloaded_error","message":"Busy."}}}]"]] \
    [list 200 text/event-stream cut [list [delta a]]]
set ::got {}
ztcl::ai::stream -key $key -url $url -command got {{user Hi}}
vwait ::end
test ai-20 {set ::got} {{error {AI HTTP 200 overloaded_error Busy.} Busy.}}
set ::got {}
ztcl::ai::stream -key $key -url $url -command got {{user Hi}}
vwait ::end
test ai-21 {set ::got} {{text a} {error {AI NET} {the connection closed before the end of the reply}}}

# 8. A status that is not 200 in a stream.
script {401 application/json plain {{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}}}
set ::got {}
ztcl::ai::stream -key $key -url $url -command got {{user Hi}}
vwait ::end
test ai-22 {set ::got} {{error {AI HTTP 401 authentication_error {invalid x-api-key}} {invalid x-api-key}}}

# 9. cancel: no more calls of the command.
script [list 200 text/event-stream chunked [list [delta a] [delta b] [ev message_stop {{"type":"message_stop"}}]]]
set ::got {}
set id [ztcl::ai::stream -key $key -url $url -command got {{user Hi}}]
ztcl::ai::cancel $id
after 200 {set ::end 1}
vwait ::end
test ai-23 {set ::got} {}
test ai-24 {catch {ztcl::ai::cancel $id} m; set m} "no stream \"$id\""

# 10. The key is in no variable of the namespace.
test ai-25 {set n 0; foreach v [info vars ::ztcl::ai::*] {if {[array exists $v]} continue; if {[string first $key [set $v]] >= 0} {incr n}}; set n} 0

# 11. models: the ids of each page, with the id of the last one as the
# start of the next page.
script {200 application/json plain {{"data":[{"type":"model","id":"m-a"},{"type":"model","id":"m-b"}],"has_more":true,"first_id":"m-a","last_id":"m-b"}}} \
    {200 application/json plain {{"data":[{"type":"model","id":"m-c"}],"has_more":false,"first_id":"m-c","last_id":"m-c"}}}
test ai-26 {ztcl::ai::models -key $key -url $url} {m-a m-b m-c}
test ai-27 {lmap r [requests] {string trimright [dict get $r line] \r}} \
    {{GET /v1/models?limit=1000 HTTP/1.1} {GET /v1/models?limit=1000&after_id=m-b HTTP/1.1}}
test ai-28 {lsearch -inline [dict get [lindex [requests] 0] headers] x-api-key*} "x-api-key: $key"
script {401 application/json plain {{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}}}
test ai-29 {list [catch {ztcl::ai models -key $key -url $url} m o] [dict get $o -errorcode] [string first $key [dict get $o -errorinfo]]} \
    {1 {AI HTTP 401 authentication_error {invalid x-api-key}} -1}
test ai-30 {catch {ztcl::ai::models} m; set m} {ztcl::ai::models needs -key}

thread::release $srv
done
