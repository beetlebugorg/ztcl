# The Tcl part of the module ztcl::fetch (src/fetch/cmd.zig).
#
# `get` writes the reply of the package http into a new file beside the
# target, FILE.part0 or the next free number, which it opens with EXCL. It
# follows each redirect itself, so that it can check the new URL: only
# http and https, no change from https to http, and no -headers for
# another server. Each request opens its socket under the network policy
# of the interpreter. Only a whole reply with the status 200, a size
# within the limit, and the given SHA-256 moves to the target, with one
# rename. After an error the new file goes away, and the target is as it
# was.
#
# A request has two limits of time. -timeout is the -timeout of http, for
# the whole request. -idle ends a request that gets no byte for that
# time: a timer looks at the progress of the request (Idle), and http
# gives the limit to the connect and the handshake of TLS, which do not
# come back to the event loop.
#
# The bytes of the file are the bytes of the server. A reply with a
# Content-Encoding is not decoded: the check of the hash is then for the
# same bytes, and a small reply cannot give a large file.
#
# `extract` checks the target, and the native command Unpack does the rest.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ztcl::fetch {
    namespace export get sha256 extract
    namespace ensemble create
    # The requests at work: the count of them, the ones that passed
    # their limit, and the timer of Idle for each.
    variable uid 0
    variable over
    array set over {}
    variable timer
    array set timer {}
    # Each control character and its form in an error text (Shown).
    variable controls {}
    for {set i 0} {$i < 160} {incr i} {
        if {$i < 32 || $i > 126} {lappend controls [format %c $i] [format {\x%02x} $i]}
    }
    unset i
}

# A text of a server for an error text. A terminal runs control characters,
# so each one is \xNN here.
proc ::ztcl::fetch::Shown {text} {
    variable controls
    return [string map $controls $text]
}

proc ::ztcl::fetch::Fail {code msg} {
    return -code error -errorcode [list ZTCL FETCH {*}$code] $msg
}

# The options of a command: DEFAULTS is a dict, and the options of COUNTS
# are integers of 0 or more. Gives the dict and the words after the
# options.
proc ::ztcl::fetch::Options {defaults counts words} {
    while {[string match -* [lindex $words 0]]} {
        set words [lassign $words key]
        if {$key eq "--"} break
        if {![dict exists $defaults $key]} {
            return -code error -errorcode [list TCL LOOKUP INDEX option $key] \
                "bad option \"$key\": must be [join [dict keys $defaults] {, }], or --"
        }
        if {![llength $words]} {
            return -code error -errorcode {TCL WRONGARGS} "option \"$key\" needs a value"
        }
        set words [lassign $words value]
        if {$key in $counts && (![string is wideinteger -strict $value] || $value < 0)} {
            return -code error -errorcode {ZTCL FETCH VALUE} \
                "bad value \"$value\" for $key: must be an integer of 0 or more"
        }
        dict set defaults $key $value
    }
    return [list $defaults $words]
}

proc ::ztcl::fetch::get {args} {
    lassign [Options {-headers {} -idle 60000 -maxbytes 1073741824 -redirects 10 -sha256 {} -timeout 0} \
        {-idle -maxbytes -redirects -timeout} $args] opts words
    if {[llength $words] != 2} {
        return -code error -errorcode {TCL WRONGARGS} \
            {wrong # args: should be "ztcl::fetch get ?-option value ...? url file"}
    }
    lassign $words url file
    set want [string tolower [dict get $opts -sha256]]
    if {$want ne "" && ![regexp {^[0-9a-f]{64}$} $want]} {
        Fail VALUE "bad value \"$want\" for -sha256: must be 64 hex digits"
    }
    if {[catch {dict size [dict get $opts -headers]}]} {
        Fail VALUE "bad value for -headers: must be a list of names and values"
    }
    # http ends a request at its -timeout with the clock. A timer alone
    # does not run during the handshake of TLS, or while a reply comes
    # with no pause.
    if {[dict get $opts -timeout] > 0 && ![llength [info commands ::clock]]} {
        Fail {CAPABILITY clock} "-timeout needs the capability clock"
    }
    set url [CheckUrl $url]
    package require http
    set file [file normalize $file]
    if {[file isdirectory $file]} {Fail FILE "\"$file\" is a directory"}

    for {set i 0} {1} {incr i} {
        set tmp $file.part$i
        if {![catch {open $tmp {WRONLY CREAT EXCL}} ch copts]} break
        if {[lindex [dict get $copts -errorcode] 1] ne "EEXIST" || $i == 1000} {
            return -options $copts $ch
        }
    }
    try {
        fconfigure $ch -translation binary
        set url [Follow $url $ch $opts]
        close $ch
        set got [sha256 $tmp]
        if {$want ne "" && $got ne $want} {
            Fail [list HASH $want $got] "the SHA-256 of \"$url\" is $got, and not $want"
        }
        set size [file size $tmp]
        Move $tmp $file
    } on error {msg eopts} {
        set msg [Shown $msg]
        catch {close $ch}
        catch {file delete -- $tmp}
        return -options [dict replace $eopts -level 1 -errorinfo $msg] $msg
    }
    return [dict create url $url size $size sha256 $got]
}

# Gives the URL with its scheme in lower case and with no fragment.
proc ::ztcl::fetch::CheckUrl {url} {
    if {![regexp -nocase {^(https?)(://[^/?#]+[^#]*)} $url -> scheme rest]} {
        Fail [list URL $url] "bad URL \"$url\": must start with http:// or https://"
    }
    return [string tolower $scheme]$rest
}

# Requests URL into the channel, with its redirects. Gives the last URL.
proc ::ztcl::fetch::Follow {url ch opts} {
    set headers [dict get $opts -headers]
    set max [dict get $opts -maxbytes]
    for {set hops 0} {1} {incr hops} {
        lassign [Request $url $ch $headers $max [dict get $opts -timeout] [dict get $opts -idle]] code line location
        if {$code == 200} {return $url}
        if {$code ni {301 302 303 307 308} || $location eq ""} {
            Fail [list STATUS $code] "\"$url\" gave the status \"$line\""
        }
        if {$hops >= [dict get $opts -redirects]} {
            Fail REDIRECT "more than [dict get $opts -redirects] redirects"
        }
        set next [CheckUrl [Resolve $url $location]]
        if {[string match https:* $url] && ![string match https:* $next]} {
            Fail REDIRECT "refused the redirect from https to \"$next\""
        }
        # A header can have a key, so only the same server gets it.
        if {[Server $url] ne [Server $next]} {set headers {}}
        set url $next
        # The body of the redirect is no part of the file.
        flush $ch
        chan truncate $ch 0
        seek $ch 0
    }
}

# One request. Gives the status code, the status line, and the Location.
# With -command the connect runs in the background, so the timers of
# -timeout and of Idle run during it. The TLS handshake does not come back
# to the event loop, so http gives it the limit of openLimit.
proc ::ztcl::fetch::Request {url ch headers max timeout idle} {
    variable uid
    variable over
    variable timer
    set id [incr uid]
    # A server that ignores the default Accept-Encoding of http gives the
    # file as it is.
    dict set headers Accept-Encoding identity
    set ::http::openLimit $idle
    set failed [catch {
        ::http::geturl $url -binary 1 -channel $ch -headers $headers -timeout $timeout \
            -progress [list ::ztcl::fetch::Progress $id $ch $max] -command list
    } token opts]
    set ::http::openLimit 0
    if {$failed} {
        if {[lrange [dict get $opts -errorcode] 0 2] eq "ZTCL TLS TIMEOUT"} {Late $url}
        # http checks the parts of the URL, such as its port, before it opens
        # a socket, and these errors have no code.
        if {[dict get $opts -errorcode] eq "NONE"} {Fail [list URL $url] "bad URL \"$url\": $token"}
        return -options $opts $token
    }
    if {$idle > 0} {
        set step [expr {max(1, min($idle / 10, 1000))}]
        Idle $id $token $step [expr {($idle + $step - 1) / $step}] {} 0
    }
    ::http::wait $token
    if {[info exists timer($id)]} {
        after cancel $timer($id)
        unset timer($id)
    }
    upvar #0 $token state
    array set reply [array get state]
    set code [::http::ncode $token]
    ::http::cleanup $token
    if {[info exists over($id)]} {
        unset over($id)
        Fail LIMIT "\"$url\" has more than $max bytes"
    }
    if {$reply(status) eq "timeout"} {Late $url}
    if {$reply(status) eq "error"} {
        lassign $reply(error) msg info ecode
        if {[lrange $ecode 0 2] eq "ZTCL TLS TIMEOUT"} {Late $url}
        # The error of http for the end of the connection inside a chunk.
        if {[string match "error in chunked encoding*" $msg]} {Cut $url}
        if {$reply(state) ne "connecting"} {Fail REPLY "\"$url\": $msg"}
        if {[string match "connect failed*" $msg]} {Fail CONNECT "\"$url\": $msg"}
        return -code error -errorcode $ecode $msg
    }
    # http reads the code from the first three digits of the first line, also
    # when that line is of no HTTP server.
    if {$reply(status) eq "ok" && ![regexp {^HTTP/1\.[0-9] [0-9]{3}( |$)} $reply(http)]} {
        Fail REPLY "\"$url\" gave no status line of HTTP"
    }
    # http has the status eof for a reply that ends in its header or
    # before its Content-Length.
    if {$reply(status) ne "ok"} {Cut $url}
    # http reads a reply with a Transfer-Encoding that it does not know to
    # the end of the connection, as the body itself.
    set coding [string tolower [Header reply transfer-encoding]]
    if {$coding ni {"" identity chunked}} {
        Fail REPLY "\"$url\" gave the unknown Transfer-Encoding \"$coding\""
    }
    return [list $code $reply(http) [Header reply location]]
}

proc ::ztcl::fetch::Cut {url} {
    return -level 2 -code error -errorcode {ZTCL FETCH CUT} \
        "\"$url\" closed the connection before the end of the reply"
}

proc ::ztcl::fetch::Late {url} {
    return -level 2 -code error -errorcode {ZTCL FETCH TIMEOUT} \
        "\"$url\" gave no whole reply in the time of -timeout, or no data in the time of -idle"
}

# Looks each STEP ms if the request has new bytes: SEEN is the progress
# of the request at the last look, and QUIET is the count of looks since
# its last change. After LIMIT looks with no change, the request ends as
# with a timeout. The timer needs no clock.
proc ::ztcl::fetch::Idle {id token step limit seen quiet} {
    variable timer
    upvar #0 $token state
    unset -nocomplain timer($id)
    if {![info exists state(status)] || $state(status) ne ""} return
    set new [list $state(state) $state(currentsize) $state(headersize)]
    if {$new ne $seen} {
        set quiet 0
    } elseif {[incr quiet] >= $limit} {
        ::http::reset $token timeout
        return
    }
    set timer($id) [after $step [list ::ztcl::fetch::Idle $id $token $step $limit $new $quiet]]
}

# The values of a response header, each one time. With one value, that is
# the value.
proc ::ztcl::fetch::Header {var header} {
    upvar 1 $var reply
    set out {}
    foreach {name value} $reply(meta) {
        if {[string equal -nocase $name $header] && $value ni $out} {lappend out $value}
    }
    return [expr {[llength $out] == 1 ? [lindex $out 0] : $out}]
}

# Runs after each block of a reply. An error here ends the request.
proc ::ztcl::fetch::Progress {id ch max token total current} {
    variable over
    upvar #0 $token state
    if {$current > $max || ([string is entier -strict $total] && $total > $max)} {
        set over($id) 1
        error "more than $max bytes"
    }
    # A Content-Encoding makes http keep the body to decode it at the end.
    # With no coding, it writes each block to the channel.
    if {$state(coding) ni {"" identity}} {
        puts -nonewline $ch $state(body)
        set state(body) ""
        set state(coding) ""
    }
}

# The scheme, the host, and the port of a URL.
proc ::ztcl::fetch::Server {url} {
    regexp {^(https?)://([^/?]+)} $url -> scheme host
    set host [string tolower $host]
    if {![regexp {:[0-9]+$} $host]} {append host [expr {$scheme eq "https" ? ":443" : ":80"}]}
    return $scheme://$host
}

# The URL that LOCATION names in a reply of URL (RFC 3986, 5.2).
proc ::ztcl::fetch::Resolve {url location} {
    if {[regexp {^[A-Za-z][A-Za-z0-9+.-]*:} $location]} {return $location}
    regexp {^([a-z]+:)(//[^/?]+)([^?]*)} $url -> scheme host path
    if {[string match //* $location]} {return $scheme$location}
    regexp {^([^?#]*)(.*)$} $location -> new query
    if {$new eq ""} {return $scheme$host$path$query}
    if {![string match /* $new]} {
        set new [string range $path 0 [string last / $path]]$new
        if {![string match /* $new]} {set new /$new}
    }
    set parts {}
    set names [lrange [split $new /] 1 end]
    foreach name $names {
        switch -- $name {
            . {}
            .. {set parts [lrange $parts 0 end-1]}
            default {lappend parts $name}
        }
    }
    if {[lindex $names end] in {. ..}} {lappend parts {}}
    return $scheme$host/[join $parts /]$query
}

proc ::ztcl::fetch::extract {args} {
    lassign [Options {-maxbytes 268435456 -maxfiles 100000 -only {} -strip 0} \
        {-maxbytes -maxfiles -strip} $args] opts words
    if {[llength $words] != 2} {
        return -code error -errorcode {TCL WRONGARGS} \
            {wrong # args: should be "ztcl::fetch extract ?-option value ...? archive folder"}
    }
    lassign $words archive dir
    set dir [file normalize $dir]
    if {![catch {file type $dir} type] && ($type ne "directory" ||
            [lsearch -not -regexp [glob -nocomplain -directory $dir -tails * .*] {^\.\.?$}] >= 0)} {
        Fail EXISTS "\"$dir\" exists and is not an empty folder"
    }
    return [Unpack $archive $dir [dict get $opts -maxbytes] [dict get $opts -maxfiles] \
        [dict get $opts -strip] [dict get $opts -only]]
}
