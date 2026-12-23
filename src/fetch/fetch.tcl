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
# The bytes of the file are the bytes of the server. A reply with a
# Content-Encoding is not decoded: the check of the hash is then for the
# same bytes, and a small reply cannot give a large file.
#
# `extract` lets the native command Unpack write the archive into a new
# folder beside the target, and then moves that folder to its name.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ztcl::fetch {
    namespace export get sha256 extract
    namespace ensemble create
    # The requests at work: the count of them, and the ones that passed
    # their limit.
    variable uid 0
    variable over
    array set over {}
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
    lassign [Options {-headers {} -maxbytes 1073741824 -redirects 10 -sha256 {} -timeout 0} \
        {-maxbytes -redirects -timeout} $args] opts words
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
        lassign [Request $url $ch $headers $max [dict get $opts -timeout]] code line location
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
proc ::ztcl::fetch::Request {url ch headers max timeout} {
    variable uid
    variable over
    set id [incr uid]
    # A server that ignores the default Accept-Encoding of http gives the
    # file as it is.
    dict set headers Accept-Encoding identity
    set failed [catch {
        ::http::geturl $url -binary 1 -channel $ch -headers $headers -timeout $timeout \
            -progress [list ::ztcl::fetch::Progress $id $ch $max]
    } token opts]
    if {[info exists over($id)]} {
        unset over($id)
        if {!$failed} {::http::cleanup $token}
        Fail LIMIT "\"$url\" has more than $max bytes"
    }
    if {$failed} {
        # The error of http for the end of the connection inside a chunk.
        if {[string match "error in chunked encoding*" $token]} {
            Fail CUT "\"$url\" closed the connection before the end of the reply"
        }
        return -options $opts $token
    }
    upvar #0 $token state
    set status $state(status)
    set result [list [::http::ncode $token] [::http::code $token]]
    set location ""
    foreach {name value} $state(meta) {
        if {[string equal -nocase $name location]} {set location $value}
    }
    lappend result $location
    # The package http takes the end of the connection as the end of the
    # reply, so a reply that is cut shows only here.
    set cut [expr {($state(state) eq "length" && $state(currentsize) < $state(totalsize)) ||
        ($state(state) eq "chunked" && $state(chunk) != -2)}]
    ::http::cleanup $token
    if {$status eq "timeout"} {Fail TIMEOUT "\"$url\" gave no whole reply in $timeout ms"}
    if {$status ne "ok" || $cut} {Fail CUT "\"$url\" closed the connection before the end of the reply"}
    return $result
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
    lassign [Options {-maxbytes 1073741824 -maxfiles 100000 -only {} -strip 0} \
        {-maxbytes -maxfiles -strip} $args] opts words
    if {[llength $words] != 2} {
        return -code error -errorcode {TCL WRONGARGS} \
            {wrong # args: should be "ztcl::fetch extract ?-option value ...? archive folder"}
    }
    lassign $words archive dir
    set dir [file normalize $dir]
    set exists [expr {![catch {file type $dir} type]}]
    if {$exists && ($type ne "directory" ||
            [lsearch -not -regexp [glob -nocomplain -directory $dir -tails * .*] {^\.\.?$}] >= 0)} {
        Fail EXISTS "\"$dir\" exists and is not an empty folder"
    }
    for {set i 0} {![MakeDir $dir.part$i]} {incr i} {
        if {$i == 1000} {Fail EXISTS "\"$dir.part$i\" exists"}
    }
    set tmp $dir.part$i
    try {
        set result [Unpack $archive $tmp [dict get $opts -maxbytes] [dict get $opts -maxfiles] \
            [dict get $opts -strip] [dict get $opts -only]]
        # With no -force, the delete fails when a file came in since.
        if {$exists} {file delete -- $dir}
        Move $tmp $dir
    } on error {msg eopts} {
        catch {file delete -force -- $tmp}
        return -options [dict replace $eopts -level 1 -errorinfo $msg] $msg
    }
    return $result
}
