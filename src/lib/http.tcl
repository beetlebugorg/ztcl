# The http package 2.10.2: the client side of HTTP/1.1. src/tcllib.zig
# has this file. It is the package of Tcl 9.1 mode. The behavior follows
# library/http/http.tcl of Tcl 9.1 (http::geturl, http::config,
# http::meta, http::metaValue, and the request and response header
# commands): the names, the options, and the error texts. The code is
# new, and it follows the manual page http.n. Tcl 8.6 mode loads http8.tcl.
#
# A request is a token, the name of an array in ::http. geturl checks
# the options and the URL, opens a socket (with -async when there is a
# -command), and writes the request when the socket is writable. The
# reply goes through the readable events of the socket: the status
# line, the header lines, and then the body, by Content-Length, by
# chunks, or to the end of the data. Finish closes or keeps the socket,
# sets the status, and calls -command. A geturl with no -command waits
# in the event loop for the status.
#
# A request with -keepalive 1 uses the one persistent socket of its
# host and port. When that socket is busy, the request waits in a
# queue and goes out after the reply before it. The requests on a
# socket do not overlap, so -pipeline has no effect on the order.
#
# The codings gzip, deflate, and compress need the zlib command. With
# no zlib command, the default Accept-Encoding is identity. The
# protocol https is registered at the start, with the TLS channels of
# the module ztcl::tls.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::http {
    variable http
    if {![info exists http]} {
        array set http {
            -accept */*
            -cookiejar {}
            -pipeline 1
            -proxyauth {}
            -proxynot {}
            -postfresh 0
            -proxyfilter http::ProxyRequired
            -proxyhost {}
            -proxyport {}
            -threadlevel 0
            -repost 0
            -urlencoding utf-8
            -zip 1
        }
        switch -- $::tcl_platform(platform),$::tcl_platform(os) {
            windows,* {set os "Windows; U; Windows NT 10.0"}
            unix,Darwin {set os "Macintosh; Intel Mac OS X 10_15"}
            default {set os "X11; $::tcl_platform(os) $::tcl_platform(machine)"}
        }
        set http(-useragent) "Mozilla/5.0 ($os) http/2.10.2 Tcl/[info patchlevel]"
        unset os
    }
    # The protocols: the default port and the command that opens the
    # channel.
    variable urlTypes
    array set urlTypes {
        http {80 ::socket {} 0 0}
        https {443 ::http::TlsSocket ::http::socketCmd 0 1}
    }
    # The command that opens the socket below the TLS channel. Secure sets
    # it to a command that gives the tunnel of a proxy.
    variable socketCmd ::socket
    # The ms that are left of the -timeout of the request whose socket
    # opens now, for the TLS handshake of TlsSocket. 0: no limit.
    variable tlsLeft 0
    # A limit in ms for the TLS handshake of each request that starts while
    # it is above 0, for a request with no -timeout too. ztcl::fetch sets it.
    variable openLimit 0
    # The persistent sockets by host and port, the request that uses
    # each, and the requests that wait for each.
    variable socketMap
    variable socketBusy
    variable socketQueue
    array set socketMap {}
    array set socketBusy {}
    array set socketQueue {}
    # 1 only in httpPipeline.test: see KeepSocket.
    variable testEof 0
    # sockOwner(sock) is the token of the request that uses the socket.
    variable sockOwner
    array set sockOwner {}
    variable registeredErrors
    array set registeredErrors {}
    variable defaultCharset iso8859-1
    # The Tcl encodings of Tcl 8.6. An encoding of this list that the
    # interpreter cannot load gives binary data in Finish.
    variable knownEncodings {
        ascii big5 cp1250 cp1251 cp1252 cp1253 cp1254 cp1255 cp1256 cp1257
        cp1258 cp437 cp737 cp775 cp850 cp852 cp855 cp857 cp860 cp861 cp862
        cp863 cp864 cp865 cp866 cp869 cp874 cp932 cp936 cp949 cp950
        dingbats ebcdic euc-cn euc-jp euc-kr gb12345 gb1988 gb2312
        gb2312-raw identity iso2022 iso2022-jp iso2022-kr iso8859-1
        iso8859-10 iso8859-11 iso8859-13 iso8859-14 iso8859-15 iso8859-16
        iso8859-2 iso8859-3 iso8859-4 iso8859-5 iso8859-6 iso8859-7
        iso8859-8 iso8859-9 jis0201 jis0208 jis0212 koi8-r koi8-u ksc5601
        maccenteuro maccroatian maccyrillic macdingbats macgreek
        maciceland macjapan macroman macromania macthai macturkish
        macukraine shiftjis symbol tis-620 unicode utf-8
    }
    namespace export config formatQuery geturl quoteString register \
        registerError reset unregister wait
}

# Sets the counter of tokens and the map of the bytes for
# formatQuery: each byte that is not unreserved in RFC 3986 gives %XX,
# and a newline gives %0D%0A. Closes the idle persistent sockets.
proc http::init {} {
    variable http
    variable formMap
    if {![info exists http(uid)]} {set http(uid) 0}
    array unset formMap
    for {set i 0} {$i < 256} {incr i} {
        set c [format %c $i]
        if {![string match {[-a-zA-Z0-9._~]} $c]} {
            set formMap($c) %[format %.2X $i]
        }
    }
    set formMap(\n) %0D%0A
    # The persistent sockets with no request are closed, as in Tcl.
    variable socketMap
    variable socketBusy
    foreach key [array names socketMap] {
        if {[info exists socketBusy($key)] && $socketBusy($key) ne ""} continue
        catch {close $socketMap($key)}
        unset socketMap($key)
        unset -nocomplain socketBusy($key)
    }
    return
}
http::init

# Does nothing. A program can replace it to see the steps of the requests.
proc http::Log {args} {}

# Logs a step of a request: `^`, the letter of the step, the number of the
# token, and the text. These are the marks that httpTest.tcl of the Tcl
# tests reads (ztcl#2611). The steps are A the call, B the start of the
# request, C its end, D the wait for the reply, E the end of the headers,
# F the end of the body, R a second try on a new socket, and X an error
# or an end with no complete reply.
proc http::Step {letter token text} {
    Log ^$letter[namespace tail $token] $text - token $token
}

proc http::config {args} {
    variable http
    set options [lsort [array names http -*]]
    if {[llength $args] == 0} {
        set out {}
        foreach o $options {lappend out $o $http($o)}
        return $out
    }
    if {[llength $args] == 1} {
        set o [lindex $args 0]
        if {$o ni $options} {
            return -code error "Unknown option $o, must be: [join $options {, }]"
        }
        return $http($o)
    }
    foreach {o v} $args {
        if {$o ni $options} {
            return -code error "Unknown option $o, must be: [join $options {, }]"
        }
    }
    if {[llength $args] % 2} {
        return -code error "Missing value for option [lindex $args end]"
    }
    foreach {o v} $args {
        if {$o in {-pipeline -postfresh -repost -zip} && ![string is boolean -strict $v]} {
            return -code error "Option $o must be a boolean, got \"$v\""
        }
        # Tcl 9.1: http.tcl, http::config.
        if {$o eq "-threadlevel" && $v ni {0 1 2}} {
            return -code error {Option -threadlevel must be 0, 1 or 2}
        }
    }
    foreach {o v} $args {set http($o) $v}
    return
}

# The default -proxyfilter: the proxy of config, when it has one.
proc http::ProxyRequired {host} {
    variable http
    if {$http(-proxyhost) ne "" && $http(-proxyport) ne ""} {
        foreach pattern $http(-proxynot) {
            if {[string match -nocase $pattern $host]} return
        }
        return [list $http(-proxyhost) $http(-proxyport)]
    }
    return
}

# The default command of https: a TLS 1.3 channel of the module
# ztcl::tls. The handshake runs before the command returns, so -async
# has no effect, and -myaddr is not supported. A request with -command or
# -timeout uses TlsLater. The handshake ends when the -timeout of the
# request ends (tlsLeft), with the error code ZTCL TLS TIMEOUT.
proc http::TlsSocket {args} {
    package require ztcl::tls
    set args [lsearch -all -inline -not -exact $args -async]
    if {[lindex $args 0] eq "-myaddr"} {set args [lrange $args 2 end]}
    lassign $args host port
    variable socketCmd
    variable tlsLeft
    set limit [expr {$tlsLeft > 0 ? [list -timeout $tlsLeft] : {}}]
    if {$socketCmd ne "::socket"} {
        return [ztcl::tls import [{*}$socketCmd $host $port] -servername $host {*}$limit]
    }
    return [ztcl::tls socket -servername $host {*}$limit $host $port]
}

# The ms that are left for the TLS handshake of the request TOKEN: those
# of its -timeout, at least 1, or its openLimit when that is less. 0 for a
# request with neither. With no command clock, as in an embedder that
# gives no capability clock, it is the whole -timeout.
proc http::Left {token} {
    variable $token
    upvar 0 $token state
    set most $state(openlimit)
    if {$state(-timeout) <= 0} {return $most}
    set left $state(-timeout)
    if {[info exists state(deadline)]} {
        set left [expr {max(1, $state(deadline) - [clock milliseconds])}]
    }
    return [expr {$most > 0 ? min($most, $left) : $left}]
}

# Ends the request TOKEN after the error ERR of its socket command. A TLS
# handshake that used up the -timeout ends it with the status timeout,
# as the timer of -timeout does.
proc http::Failed {token err opts} {
    if {[string match {ZTCL TLS TIMEOUT*} [dict get $opts -errorcode]]} {
        reset $token timeout
    } else {
        Finish $token $err
    }
}

proc http::register {proto port command {socketCmdVarName {}} {useSockThread 0} {endToEndProxy 0}} {
    variable urlTypes
    foreach v {useSockThread endToEndProxy} {
        if {![string is boolean -strict [set $v]]} {
            return -code error "expected boolean value but got \"[set $v]\""
        }
    }
    if {$endToEndProxy && $socketCmdVarName eq ""} {
        return -code error "endToEndProxy needs a socketCmdVarName"
    }
    set urlTypes([string tolower $proto]) [list $port $command $socketCmdVarName $useSockThread $endToEndProxy]
}

proc http::unregister {proto} {
    variable urlTypes
    set lower [string tolower $proto]
    if {![info exists urlTypes($lower)]} {
        return -code error "unsupported url type \"$proto\""
    }
    set old $urlTypes($lower)
    unset urlTypes($lower)
    return $old
}

proc http::registerError {sock args} {
    variable registeredErrors
    if {[llength $args] > 1} {
        return -code error "wrong # args: should be \"http::registerError sock ?message?\""
    }
    if {[llength $args] == 1} {
        set registeredErrors($sock) [lindex $args 0]
    }
    if {[info exists registeredErrors($sock)]} {return $registeredErrors($sock)}
    return
}

# The x-url-encoding of a string with the -urlencoding of config.
proc http::mapReply {string} {
    variable http
    variable formMap
    set out ""
    set string [encoding convertto $http(-urlencoding) $string]
    foreach c [split $string ""] {
        if {[info exists formMap($c)]} {append out $formMap($c)} else {append out $c}
    }
    return $out
}

proc http::quoteString {string} {
    return [mapReply $string]
}

proc http::formatQuery {args} {
    if {[llength $args] % 2} {
        return -code error "Incorrect number of arguments, must be an even number."
    }
    set out {}
    foreach {k v} $args {
        lappend out [mapReply $k]=[mapReply $v]
    }
    return [join $out &]
}

# The Tcl encoding of a charset name of HTTP, or binary.
proc http::CharsetToEncoding {charset} {
    variable knownEncodings
    set charset [string tolower [string trim $charset {"' }]]
    if {[regexp {^iso-?8859-?([0-9]+)$} $charset -> n]} {
        set enc iso8859-$n
    } elseif {[regexp {^iso-?2022-?(jp|kr)$} $charset -> n]} {
        set enc iso2022-$n
    } elseif {[regexp {^shift[-_]?jis$} $charset]} {
        set enc shiftjis
    } elseif {[regexp {^(?:windows|cp|ibm)-?([0-9]+)$} $charset -> n]} {
        set enc cp$n
    } elseif {$charset in {us-ascii ascii}} {
        set enc ascii
    } elseif {[regexp {^(?:iso-?)?lat(?:in)?-?([0-9]+)$} $charset -> n]} {
        switch -- $n {
            1 - 2 - 3 {set enc iso8859-$n}
            5 {set enc iso8859-9}
            default {return binary}
        }
    } else {
        set enc $charset
    }
    if {$enc in $knownEncodings || $enc in [encoding names]} {return $enc}
    return binary
}

# Gives the parts of a URL: proto host port (empty for the default)
# srvurl (the path and the query), and the user.
proc http::ParseUrl {url strict} {
    variable urlTypes
    set proto http
    if {[regexp {^([a-zA-Z][-+.a-zA-Z0-9]*)://(.*)$} $url -> proto rest]} {
    } elseif {[regexp {^//(.*)$} $url -> rest]} {
    } elseif {[string match /* $url]} {
        return -code error "Missing host part: $url"
    } elseif {[regexp {^[^/?#:]+:[0-9]*(?:[/?#]|$)} $url]} {
        set rest $url
    } elseif {[regexp {^[^/?#]*:} $url]} {
        return -code error "Unsupported URL: $url"
    } else {
        set rest $url
    }
    set proto [string tolower $proto]
    if {![info exists urlTypes($proto)]} {
        return -code error "Unsupported URL type \"$proto\""
    }
    # The fragment is for the client only.
    set i [string first # $rest]
    if {$i >= 0} {set rest [string range $rest 0 [expr {$i - 1}]]}
    regexp {^([^/?]*)(.*)$} $rest -> authority srvurl
    set user ""
    set i [string last @ $authority]
    if {$i >= 0} {
        set user [string range $authority 0 [expr {$i - 1}]]
        set authority [string range $authority [expr {$i + 1}] end]
    }
    set port ""
    if {[regexp {^\[([^\]]*)\](?::(.*))?$} $authority -> host port]} {
    } elseif {[regexp {^([^:]*)(?::(.*))?$} $authority -> host port]} {
    }
    if {$host eq ""} {
        return -code error "Missing host part: $url"
    }
    if {$port ne "" && (![string is digit -strict $port] || $port > 65535)} {
        return -code error "Invalid port number: $port"
    }
    # The host and the path go in the head of the request, where a space
    # or an end of a line starts another field. -strict 0 allows other
    # characters, such as letters outside ASCII.
    CheckHead $host "URL host"
    CheckHead $srvurl "URL path"
    if {$strict} {
        CheckPart $user {[-a-zA-Z0-9._~!$&'()*+,;=:%]} user
        CheckPart $srvurl {[-a-zA-Z0-9._~!$&'()*+,;=:@/?%]} path
    }
    if {![string match /* $srvurl]} {set srvurl /$srvurl}
    return [list $proto $host $port $srvurl $user]
}

# An error for a space or a control character in a word of the head of a
# request.
proc http::CheckHead {text what} {
    if {[regexp {[\x00-\x20\x7f]} $text]} {
        return -code error "Illegal characters in $what"
    }
}

# A value of a header with no control character but the tab.
proc http::CleanValue {text} {
    return [regsub -all {[\x00-\x08\x0a-\x1f\x7f]} $text ""]
}

# An error for a character that is not in the class and not a letter or a
# digit of Unicode, or for a % that does not start a hex pair.
proc http::CheckPart {text class what} {
    foreach c [split $text ""] {
        if {![string match $class $c] && ![string is wordchar $c]} {
            return -code error "Illegal characters in URL $what"
        }
    }
    set i -1
    while {[set i [string first % $text [incr i]]] >= 0} {
        if {![regexp {^%[0-9a-fA-F]{2}} [string range $text $i end]]} {
            return -code error "Illegal encoding character usage\
                \"[string range $text $i [expr {$i + 2}]]\" in URL $what"
        }
    }
}

proc http::geturl {url args} {
    variable http
    variable urlTypes
    variable socketMap
    variable socketBusy
    variable socketQueue
    set options {-binary -blocksize -channel -command -guesstype -handler -headers
        -keepalive -method -myaddr -progress -protocol -query
        -queryblocksize -querychannel -queryprogress -strict -timeout
        -type -validate}
    # The options are checked before a token exists.
    set opts [dict create -binary 0 -blocksize 8192 -headers {} \
        -keepalive 0 -protocol 1.1 -queryblocksize 8192 -strict 1 \
        -timeout 0 -type application/x-www-form-urlencoded -validate 0]
    foreach {flag value} $args {
        if {$flag ni $options} {
            return -code error "Unknown option $flag, can be: [join $options {, }]"
        }
        switch -- $flag {
            -binary - -guesstype - -keepalive - -strict - -validate {
                if {![string is boolean -strict $value]} {
                    return -code error "Bad value for $flag ($value), must be boolean"
                }
            }
            -blocksize - -queryblocksize - -timeout {
                if {![string is integer -strict $value] || $value < 0} {
                    return -code error "Bad value for $flag ($value), must be integer"
                }
            }
            -headers {
                if {[catch {llength $value}]} {
                    return -code error "Bad value for -headers ($value), must be list"
                }
                if {[llength $value] % 2} {
                    return -code error "Bad value for -headers ($value),\
                        number of list elements must be even"
                }
            }
        }
        dict set opts $flag $value
    }
    foreach flag {-method -protocol} {
        if {[dict exists $opts $flag]} {CheckHead [dict get $opts $flag] $flag}
    }
    # The names and the values of the headers. As in Tcl, a name loses the
    # white space at its ends, each other space is a hyphen, and a header with
    # an empty name does not go out.
    set headers {}
    foreach {k v} [dict get $opts -headers] {
        set k [string map {" " -} [string trim $k]]
        CheckHead $k "a name of -headers"
        if {$k ne ""} {lappend headers $k [CleanValue $v]}
    }
    dict set opts -headers $headers
    dict set opts -type [CleanValue [dict get $opts -type]]
    if {[llength $args] % 2} {
        return -code error "Missing value for option [lindex $args end]"
    }
    lassign [ParseUrl $url [dict get $opts -strict]] proto host port srvurl
    lassign $urlTypes($proto) defport defcmd cmdvar - endtoend
    if {$port eq ""} {set port $defport; set hostport $host} else {set hostport $host:$port}
    if {[string first : $host] >= 0} {
        set hostport "\[$host\][expr {$port == $defport ? "" : ":$port"}]"
    }

    if {![info exists http(uid)]} {set http(uid) 0}
    set token [namespace current]::[incr http(uid)]
    variable $token
    upvar 0 $token state
    array unset state
    array set state $opts
    array set state {
        binary 0 body {} charset {} coding {} connection keep-alive
        currentsize 0 http {} meta {} requestHeaders {} queryoffset 0 querylength 0
        headersize 0 reusing 0 sock {} state connecting status {} totalsize 0
        transfer {} tunnel {} tunneled 0 type text/html
    }
    set state(url) $url
    set state(charset) $::http::defaultCharset
    set state(openlimit) $::http::openLimit

    # The method and the body of the request.
    if {[info exists state(-querychannel)]} {
        fconfigure $state(-querychannel) -translation binary
        set state(method) POST
    } elseif {[info exists state(-query)] && $state(-query) ne ""} {
        set q $state(-query)
        if {![regexp {^[\x00-\xff]*$} $q]} {set q [encoding convertto utf-8 $q]}
        set state(-query) $q
        set state(querylength) [string length $q]
        set state(method) POST
    } elseif {$state(-validate)} {
        set state(method) HEAD
    } else {
        set state(method) GET
    }
    if {[info exists state(-method)] && $state(-method) ne ""} {
        set state(method) $state(-method)
    }
    # A -handler gets the body as the server sends it, so the request
    # is HTTP/1.0 and asks for no coding.
    if {[info exists state(-handler)]} {
        set state(-protocol) 1.0
        set state(-keepalive) 0
    }
    if {$state(method) eq "POST" && $http(-postfresh)} {
        set state(-keepalive) 0
    }
    foreach {k v} $state(-headers) {
        if {[string equal -nocase $k Upgrade]} {set state(-keepalive) 0}
    }
    if {$state(-protocol) eq "1.0"} {set state(-keepalive) 0}

    # The proxy, from the filter of config.
    set target $host
    set tport $port
    set state(proxy) 0
    if {![catch {uplevel #0 [concat $http(-proxyfilter) [list $host]]} p] &&
            [llength $p] == 2} {
        lassign $p target tport
        if {$endtoend} {
            # The request goes to the server, through the proxy.
            set bracket [expr {[string first : $host] >= 0 ? "\[$host\]" : $host}]
            set state(tunnel) [list $bracket:$port $host $port $cmdvar]
        } else {
            set state(proxy) 1
            set srvurl $proto://$hostport$srvurl
        }
    }
    set state(srvurl) $srvurl
    set state(hostport) $hostport
    # The socket of one protocol must not serve another one: https on the
    # port of an http socket would go out in the clear. A tunnel serves the
    # server at its end only.
    set state(key) [list $target:$tport $defcmd {*}[lrange $state(tunnel) 0 0]]
    # A request can wait, and config can name another proxy before it goes.
    set state(proxyauth) $http(-proxyauth)
    set state(target) [list $target $tport]
    set state(defcmd) $defcmd

    Step A $token "URL $url"
    if {$state(-timeout) > 0} {
        if {[llength [info commands ::clock]]} {
            set state(deadline) [expr {[clock milliseconds] + $state(-timeout)}]
        }
        set state(after) [after $state(-timeout) [list http::reset $token timeout]]
    }

    set key $state(key)
    if {[info exists socketBusy($key)] && $socketBusy($key) ne "" && ![array exists $socketBusy($key)]} {
        Gone $socketBusy($key)
    }
    if {$state(-keepalive) && [info exists socketBusy($key)] && $socketBusy($key) ne ""} {
        # A request uses the socket, or opens it soon: this one waits.
        lappend socketQueue($key) $token
    } elseif {$state(-keepalive) && [info exists socketMap($key)]} {
        set state(sock) $socketMap($key)
        set state(reusing) 1
        set socketBusy($key) $token
        set ::http::sockOwner($state(sock)) $token
        fileevent $state(sock) readable {}
        Connected $token
    } elseif {[catch {OpenSocket $token} err opts]} {
        if {[string match {ZTCL TLS TIMEOUT*} [dict get $opts -errorcode]]} {
            # The TLS handshake used up the -timeout.
            reset $token timeout
            return $token
        }
        if {[info exists state(-command)]} {
            Finish $token $err
            return $token
        }
        catch {after cancel $state(after)}
        unset state
        return -options $opts $err
    }
    if {![info exists state(-command)]} {
        wait $token
        # A callback freed the token.
        if {![array exists state]} {return $token}
        if {$state(status) eq "error"} {
            set err [lindex $state(error) 0]
            cleanup $token
            return -code error $err
        }
    }
    return $token
}

# True for a request whose socket connects in the event loop: with
# -command, and with -timeout, as its timer runs there.
proc http::Async {token} {
    variable $token
    upvar 0 $token state
    return [expr {[info exists state(-command)] || $state(-timeout) > 0}]
}

# True when TLS starts on the plain socket of the request after its
# connect. ztcl::tls socket would hold the event loop until the server
# answers the connect.
proc http::TlsLater {token} {
    variable $token
    upvar 0 $token state
    return [expr {$state(tunnel) eq "" && $state(defcmd) eq "::http::TlsSocket" &&
        $::http::socketCmd eq "::socket" && [Async $token]}]
}

# Opens a new socket for the request. With -command or -timeout the
# socket is -async, and the writable event gives the end of the connection.
proc http::OpenSocket {token} {
    variable $token
    upvar 0 $token state
    variable socketMap
    variable socketBusy
    variable socketQueue
    variable sockOwner
    unset -nocomplain sockOwner($state(sock))
    set state(tunneled) 0
    set later [TlsLater $token]
    set cmd [expr {$state(tunnel) eq "" && !$later ? $state(defcmd) : "::socket"}]
    if {[info exists state(-myaddr)]} {lappend cmd -myaddr $state(-myaddr)}
    if {[Async $token]} {lappend cmd -async}
    variable tlsLeft [Left $token]
    try {
        set sock [uplevel #0 [concat $cmd $state(target)]]
    } finally {
        set tlsLeft 0
    }
    set state(sock) $sock
    set sockOwner($sock) $token
    set state(reusing) 0
    if {$state(-keepalive)} {
        set key $state(key)
        if {[info exists socketMap($key)]} {
            catch {close $socketMap($key)}
        }
        set socketMap($key) $sock
        set socketBusy($key) $token
        if {![info exists socketQueue($key)]} {set socketQueue($key) {}}
    }
    if {[Async $token]} {
        fileevent $sock writable [list http::Connected $token $sock]
    } else {
        Connected $token
    }
}

# Asks the proxy for a connection to the server. A Proxy-Authorization of
# -headers goes to the proxy, in place of -proxyauth.
proc http::AskProxy {token} {
    variable http
    variable $token
    upvar 0 $token state
    set sock $state(sock)
    set name [lindex $state(tunnel) 0]
    set auth [expr {[info exists state(proxyauth)] ? [CleanValue $state(proxyauth)] : ""}]
    foreach {k v} $state(-headers) {
        if {[string equal -nocase $k Proxy-Authorization]} {set auth $v}
    }
    set req "CONNECT $name HTTP/1.1\r\nHost: $name\r\n"
    append req "User-Agent: [CleanValue $http(-useragent)]\r\n"
    if {$auth ne ""} {append req "Proxy-Authorization: $auth\r\n"}
    set state(state) proxy
    fconfigure $sock -translation binary -blocking 0 -buffering full
    if {[catch {
        puts -nonewline $sock [encoding convertto -profile replace iso8859-1 $req\r\n]
        flush $sock
    } err]} {
        Finish $token $err
        return
    }
    fileevent $sock readable [list http::ProxyEvent $token $sock]
}

# Reads the answer of the proxy. A 2xx opens the tunnel, and each other
# answer ends the request with an error: its text is not from the server.
proc http::ProxyEvent {token given} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} {
        Gone $token $given
        return
    }
    set sock $state(sock)
    set name [lindex $state(tunnel) 0]
    while {1} {
        if {[catch {gets $sock line} n]} {
            Finish $token $n
            return
        }
        if {[Large $token $n]} return
        if {$n < 0} {
            if {[eof $sock]} {
                Finish $token "the proxy closed the connection before its answer for $name"
            }
            return
        }
        set line [string trimright $line \r]
        if {$state(http) eq ""} {
            set state(http) [CleanValue $line]
            if {![regexp {^HTTP/1\.[0-9] [0-9]{3}( |$)} $line]} {
                Finish $token "bad answer of the proxy for $name: [string range $state(http) 0 200]"
                return
            }
        } elseif {$line eq ""} {
            set code [ncode $token]
            if {$code >= 200} break
            # An interim answer.
            set state(http) ""
            set state(meta) {}
        } elseif {[regexp {^([^:]+):[ \t]*(.*)$} $line -> k v]} {
            lappend state(meta) [string tolower $k] [string trim $v]
        }
    }
    if {$code >= 300} {
        Finish $token "the proxy refused the connection to $name: [string range $state(http) 0 200]"
        return
    }
    # The server sends no byte before the client starts TLS, so such a byte
    # is from the proxy.
    if {[Stale $sock]} {
        Finish $token "the proxy closed the connection or sent data after its answer for $name"
        return
    }
    array set state {http {} meta {} headersize 0}
    Secure $token
}

# Runs the command of the protocol on the open socket, a tunnel or that of
# TlsLater, and sends the request. The variable of http::register gives the
# command its socket.
proc http::Secure {token} {
    variable $token
    upvar 0 $token state
    variable socketMap
    variable sockOwner
    if {$state(tunnel) eq ""} {
        lassign $state(target) host port
        set cmdvar ::http::socketCmd
    } else {
        lassign $state(tunnel) name host port cmdvar
    }
    set sock $state(sock)
    fileevent $sock readable {}
    fconfigure $sock -blocking 1
    if {[catch {
        upvar #0 $cmdvar var
        set old $var
        set var [list ::http::Tunnel $sock]
        variable tlsLeft [Left $token]
        try {
            set new [uplevel #0 [concat $state(defcmd) [list $host $port]]]
        } finally {
            set var $old
            set tlsLeft 0
        }
    } err opts]} {
        if {[Active $token]} {Failed $token $err $opts}
        return
    }
    if {![Active $token]} {
        # The request ended while the command ran.
        catch {close $new}
        return
    }
    if {$new ne $sock} {
        unset -nocomplain sockOwner($sock)
        set sockOwner($new) $token
        if {[info exists socketMap($state(key))] && $socketMap($state(key)) eq $sock} {
            set socketMap($state(key)) $new
        }
        set state(sock) $new
    }
    set state(tunneled) 1
    Connected $token $new
}

# The socket command of a protocol for a request through a proxy.
proc http::Tunnel {sock args} {return $sock}

# Writes the request line and the headers, and then the body.
proc http::Connected {token {given ""}} {
    variable http
    variable $token
    upvar 0 $token state
    if {![array exists state]} {
        Gone $token $given
        return
    }
    # A request of the queue that ended before its turn.
    if {$state(status) ne ""} return
    set sock $state(sock)
    variable testEof
    if {$state(reusing) && !$testEof && [Stale $sock]} {
        if {[catch {OpenSocket $token} err opts]} {Failed $token $err $opts}
        return
    }
    fileevent $sock writable {}
    if {[catch {fconfigure $sock -error} err] == 0 && $err ne ""} {
        Finish $token "connect failed: $err"
        return
    }
    if {$state(tunnel) ne "" && !$state(tunneled) && !$state(reusing)} {
        AskProxy $token
        return
    }
    if {!$state(tunneled) && !$state(reusing) && [TlsLater $token]} {
        Secure $token
        return
    }
    set state(state) header
    fconfigure $sock -translation binary -blocking 0 -buffering full
    set given {}
    foreach {k v} $state(-headers) {lappend given [string tolower $k]}
    set req "$state(method) $state(srvurl) HTTP/$state(-protocol)\r\n"
    # One Host header: the values of -headers, joined, or the default.
    set hosts {}
    foreach {k v} $state(-headers) {
        if {[string tolower $k] eq "host" && $v ne ""} {lappend hosts $v}
    }
    append req "Host: [expr {[llength $hosts] ? [join $hosts ", "] : $state(hostport)}]\r\n"
    if {$state(proxy) && $state(proxyauth) ne "" && "proxy-authorization" ni $given} {
        append req "Proxy-Authorization: [CleanValue $state(proxyauth)]\r\n"
    }
    if {"user-agent" ni $given} {append req "User-Agent: [CleanValue $http(-useragent)]\r\n"}
    set connline ""
    if {"connection" ni $given} {
        set connline "Connection: [expr {$state(-keepalive) ? "keep-alive" : "close"}]\r\n"
    }
    foreach {k v} $state(-headers) {
        if {[string tolower $k] eq "host"} continue
        # The credentials of the proxy do not go to the server.
        if {$state(tunnel) ne "" && [string tolower $k] eq "proxy-authorization"} continue
        if {[string tolower $k] eq "content-length"} {set state(querylength) $v}
        append req "$k: $v\r\n"
    }
    if {"accept" ni $given} {append req "Accept: [CleanValue $http(-accept)]\r\n"}
    if {"accept-encoding" ni $given && ![info exists state(-handler)]} {
        if {$http(-zip) && [llength [info commands ::zlib]]} {
            append req "Accept-Encoding: gzip,deflate\r\n"
        } else {
            append req "Accept-Encoding: identity\r\n"
        }
    }
    append req $connline
    set post [expr {[info exists state(-querychannel)] || $state(querylength) > 0}]
    if {$post} {
        if {"content-type" ni $given} {append req "Content-Type: $state(-type)\r\n"}
        if {"content-length" ni $given} {
            if {[info exists state(-querychannel)]} {
                set qc $state(-querychannel)
                set start [tell $qc]
                if {$start < 0 || [catch {seek $qc 0 end; set end [tell $qc]; seek $qc $start}]} {
                    Finish $token "Unable to determine size of querychannel data"
                    return
                }
                set state(querylength) [expr {$end - $start}]
            }
            append req "Content-Length: $state(querylength)\r\n"
        }
    }
    append req "\r\n"
    # A small body goes out with the headers: a server that closed the
    # socket would else end the request before its body.
    set body ""
    if {$post && ![info exists state(-querychannel)] && ![info exists state(-queryprogress)] &&
            $state(querylength) == [string length $state(-query)] &&
            $state(querylength) <= $state(-queryblocksize)} {
        set body $state(-query)
        set state(queryoffset) $state(querylength)
        set post 0
    }
    set state(requestHeaders) {}
    foreach line [lrange [split $req \n] 1 end] {
        if {[regexp {^([^:]+):\s*(.*?)\r?$} $line -> k v]} {
            lappend state(requestHeaders) [string tolower $k] $v
        }
    }
    Step B $token "begin sending request"
    if {[catch {
        puts -nonewline $sock [encoding convertto -profile replace iso8859-1 $req]$body
        flush $sock
    } err]} {
        Finish $token $err
        return
    }
    fileevent $sock readable [list http::Event $token $sock]
    if {$post} {
        fileevent $sock writable [list http::Write $token $sock]
    } else {
        Sent $token
    }
}

# The whole request is written.
proc http::Sent {token} {
    Step C $token "end sending request"
    Step D $token "begin receiving response"
}

# Writes one block of the body of a POST.
proc http::Write {token {given ""}} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} {
        Gone $token $given
        return
    }
    set sock $state(sock)
    set n $state(-queryblocksize)
    if {[catch {
        if {[info exists state(-querychannel)]} {
            set left [expr {$state(querylength) - $state(queryoffset)}]
            set block [read $state(-querychannel) [expr {min($n, $left)}]]
        } else {
            set left [expr {min($n, $state(querylength) - $state(queryoffset))}]
            set block [string range $state(-query) $state(queryoffset) \
                [expr {$state(queryoffset) + $left - 1}]]
        }
        if {$block eq "" && $left > 0} {
            # The body ends before the Content-Length of the request. The
            # server waits for the rest, so the socket serves no other
            # request.
            set state(querylength) $state(queryoffset)
            set state(shortquery) 1
        }
        puts -nonewline $sock $block
        flush $sock
        incr state(queryoffset) [string length $block]
    } err]} {
        # The server may answer before it reads the whole body.
        set state(posterror) $err
        fileevent $sock writable {}
        return
    }
    if {$state(queryoffset) >= $state(querylength)} {
        fileevent $sock writable {}
        Sent $token
    }
    if {[info exists state(-queryprogress)] && $state(-queryprogress) ne ""} {
        uplevel #0 [concat $state(-queryprogress) \
            [list $token $state(querylength) $state(queryoffset)]]
    }
}

# Reads the reply: the status line, the headers, and the body.
proc http::Event {token {given ""}} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} {
        Gone $token $given
        return
    }
    set sock $state(sock)
    if {$state(state) eq "header"} {
        set turns 0
        while {1} {
            if {([incr turns] & 255) == 0 && [Late $token]} return
            if {[catch {gets $sock line} n]} {
                Finish $token $n
                return
            }
            if {[Large $token $n]} return
            if {$n < 0} {
                if {[eof $sock]} {
                    if {$state(http) eq "" && $state(reusing) && [Retry $token]} return
                    Eof $token
                }
                return
            }
            set line [string trimright $line \r]
            if {$state(http) eq ""} {
                if {$line eq ""} continue
                set state(http) $line
                continue
            }
            if {$line ne ""} {
                if {[regexp {^([^:]+):[ \t]*(.*)$} $line -> k v]} {
                    set v [string trim $v]
                    lappend state(meta) [string tolower $k] $v
                    switch -- [string tolower $k] {
                        content-type {
                            set state(type) $v
                            if {[regexp -nocase {charset\s*=\s*"?([^";]+)} $v -> cs]} {
                                set state(charset) [string trim $cs]
                            }
                        }
                        content-length {
                            # Two lengths, or one that is not a number,
                            # leave the end of the body open.
                            if {![regexp {^0*([0-9]{1,18})$} $v -> v] ||
                                    ([info exists state(length)] && $state(length) != $v)} {
                                set state(length) -1
                            } else {
                                set state(length) $v
                            }
                            set state(totalsize) $v
                        }
                        content-encoding {set state(coding) [string tolower $v]}
                        transfer-encoding {set state(transfer) [string tolower $v]}
                        connection {
                            # The tokens of the header, as a list, in
                            # place of the default keep-alive.
                            set state(connection) {}
                            foreach w [split [string tolower $v] ,] {
                                set w [string trim $w]
                                if {$w ne ""} {lappend state(connection) $w}
                            }
                        }
                    }
                }
                continue
            }
            # The end of the headers.
            set code [ncode $token]
            if {$code ne "" && $code >= 100 && $code < 200 && $code != 101} {
                # An interim reply: the real one follows.
                set state(http) ""
                set state(meta) {}
                unset -nocomplain state(length)
                array set state {totalsize 0 coding {} transfer {} type text/html connection keep-alive}
                set state(charset) $::http::defaultCharset
                continue
            }
            Step E $token "end of response headers"
            Body $token
            return
        }
    }
    if {[info exists state(-handler)]} {
        fileevent $sock readable {}
        if {[catch {uplevel #0 [concat $state(-handler) [list $sock $token]]} n]} {
            if {[Active $token]} {Finish $token $n}
            return
        }
        if {![info exists state(sock)]} {
            Gone $token $sock
            return
        }
        if {[string is integer -strict $n]} {incr state(currentsize) $n}
        if {[Active $token]} {Progress $token}
        if {![array exists state]} {Gone $token $sock}
        if {![Active $token]} return
        if {$state(totalsize) > 0 && $state(currentsize) >= $state(totalsize)} {
            Done $token
        } elseif {[eof $sock]} {
            Done $token [expr {$state(totalsize) > 0 ? "eof" : "ok"}]
        } elseif {$state(status) eq ""} {
            fileevent $sock readable [list http::Event $token $sock]
        }
        return
    }
    if {[catch {
        if {$state(state) eq "chunked"} {
            Chunks $token
        } else {
            Block $token
        }
        if {![array exists state]} {Gone $token $sock}
    } err opts]} {
        if {![array exists state]} {Gone $token $sock}
        # An error of a callback after its reset is a background error.
        if {![Active $token]} {return -options $opts $err}
        Finish $token $err
    }
}

# Ends the request with an error when a line of the reply has more than
# 65,536 bytes, or all lines of the headers of the reply, with the ones
# of 1xx replies and of a trailer, have more than 1 MiB. N is the result
# of gets.
proc http::Large {token n} {
    variable $token
    upvar 0 $token state
    if {$n < 0} {
        set n [chan pending input $state(sock)]
    } else {
        incr state(headersize) [expr {$n + 1}]
    }
    if {$n <= 65536 && $state(headersize) <= 1048576} {return 0}
    Finish $token "header too large"
    return 1
}

# 1 when the time of -timeout is over: the request ends with the status
# timeout. A loop over the data of a fast server does not come back to
# the event loop, so the timer of -timeout cannot run. Such a loop calls
# this at each 256th turn.
proc http::Late {token} {
    variable $token
    upvar 0 $token state
    if {![info exists state(deadline)] || [clock milliseconds] < $state(deadline)} {return 0}
    reset $token timeout
    return 1
}

# 1 when the request has not ended. A callback of the script can reset
# the request or free its token.
proc http::Active {token} {
    variable $token
    upvar 0 $token state
    return [expr {[info exists state(status)] && $state(status) eq ""}]
}

# Reads one block of a body with no chunks.
proc http::Block {token} {
    variable $token
    upvar 0 $token state
    set sock $state(sock)
    set n $state(-blocksize)
    if {$state(state) eq "length"} {
        set n [expr {min($n, $state(totalsize) - $state(currentsize))}]
    }
    set block [read $sock $n]
    if {$block ne ""} {
        incr state(currentsize) [string length $block]
        Store $token $block
        Progress $token
        if {![Active $token]} return
    }
    if {$state(state) eq "length" && $state(currentsize) >= $state(totalsize)} {
        Done $token
    } elseif {[eof $sock]} {
        # With a Content-Length, the end of the data comes too soon.
        set state(connection) close
        Done $token [expr {$state(state) eq "length" ? "eof" : "ok"}]
    }
}

# Sets up the read of the body, after the headers.
proc http::Body {token} {
    variable $token
    upvar 0 $token state
    set state(binary) $state(-binary)
    if {!$state(binary)} {
        set t [string tolower [lindex [split $state(type) {;}] 0]]
        set t [string trim $t]
        if {![string match text/* $t] && ![regexp {^application/(xml|.*\+xml|json|.*\+json|javascript|x-www-form-urlencoded|x-tcl)$} $t]} {
            set state(binary) 1
        }
    }
    # The bytes of a binary body go to -channel with no change of line
    # ends or encoding: on Windows a file writes crlf by default
    # (http-4.6).
    if {$state(binary) && [info exists state(-channel)]} {
        fconfigure $state(-channel) -translation binary
    }
    set code [ncode $token]
    if {$state(method) eq "HEAD" || $code in {204 304}} {
        Done $token
        return
    }
    if {[string match *chunked* $state(transfer)]} {
        set state(state) chunked
        set state(chunk) -1
    } elseif {[info exists state(length)] && $state(length) < 0} {
        Finish $token "bad Content-Length in the reply"
        return
    } elseif {[info exists state(length)]} {
        set state(state) length
        if {$state(totalsize) == 0} {
            Done $token
            return
        }
    } else {
        set state(state) eof
        # A reply with no length ends at the end of the data.
        set state(connection) close
    }
    # The rest of the reply may be in the buffer of the channel.
    Event $token
}

# Reads chunks: a size line, the data, and the end of the line, until
# the chunk of size 0 and its trailer. state(chunk) is the count of bytes
# that are left of the data of a chunk, -1 before a size line, -3 before
# the line end of the data of a chunk, and -2 in the trailer.
proc http::Chunks {token} {
    variable $token
    upvar 0 $token state
    set sock $state(sock)
    set turns 0
    while {1} {
        if {([incr turns] & 255) == 0 && [Late $token]} return
        if {$state(chunk) == -1 || $state(chunk) == -3} {
            set n [gets $sock line]
            if {$n < 0} {
                if {[chan pending input $sock] > 65536} {
                    Finish $token "header too large"
                    return
                }
                break
            }
            set line [string trim $line]
            if {$line eq ""} {
                # One empty line ends the data of a chunk. Each other one
                # counts as a line of the headers, so a server that sends
                # only empty lines reaches the limit.
                if {$state(chunk) == -1 && [Large $token $n]} return
                set state(chunk) -1
                continue
            }
            if {![regexp {^([0-9a-fA-F]{1,15})[ \t]*(?:;.*)?$} $line -> hex] || ![scan $hex %llx size]} {
                Finish $token "bad chunk size \"$line\""
                return
            }
            if {$size == 0} {
                set state(chunk) -2
                continue
            }
            set state(chunk) $size
        } elseif {$state(chunk) == -2} {
            # The trailer ends at an empty line.
            set n [gets $sock line]
            if {[Large $token $n]} return
            if {$n < 0} break
            if {[string trim $line] eq ""} {
                Done $token
                return
            }
        } else {
            set n [expr {min($state(chunk), $state(-blocksize))}]
            set block [read $sock $n]
            if {$block eq ""} break
            incr state(chunk) -[string length $block]
            incr state(currentsize) [string length $block]
            set state(totalsize) $state(currentsize)
            Store $token $block
            Progress $token
            if {![Active $token]} return
            if {$state(chunk) == 0} {set state(chunk) -3}
        }
    }
    if {[eof $sock]} {
        set state(connection) close
        # The body is complete at the chunk of size 0. As in Tcl, a
        # trailer with no empty line at its end is no error.
        if {$state(chunk) == -2} {
            Done $token
        } else {
            Finish $token "error in chunked encoding - fetch terminated"
        }
    }
}

# Keeps a block of the body: in state(body), or in the -channel when
# the body needs no decoding.
proc http::Store {token block} {
    variable $token
    upvar 0 $token state
    if {[info exists state(-channel)] && $state(coding) in {"" identity} && $state(binary)} {
        puts -nonewline $state(-channel) $block
    } else {
        append state(body) $block
    }
}

proc http::Progress {token} {
    variable $token
    upvar 0 $token state
    if {[info exists state(-progress)] && $state(-progress) ne ""} {
        uplevel #0 [concat $state(-progress) \
            [list $token $state(totalsize) $state(currentsize)]]
    }
}

# The end of the data before the reply or in its headers.
proc http::Eof {token} {
    variable $token
    upvar 0 $token state
    set state(status) eof
    Finish $token
}

# Sends the request again on a new socket, when the server closed a
# persistent socket before it gave a reply. A POST goes again only
# with -repost.
proc http::Retry {token} {
    variable http
    variable $token
    upvar 0 $token state
    variable socketMap
    if {$state(method) eq "POST" && !$http(-repost)} {
        Step X $token "the server closed the socket, and -repost is 0"
        return 0
    }
    if {[info exists state(retried)]} {return 0}
    set state(retried) 1
    set key $state(key)
    catch {close $state(sock)}
    if {[info exists socketMap($key)] && $socketMap($key) eq $state(sock)} {
        unset socketMap($key)
    }
    set state(queryoffset) 0
    Step R $token "try again on a new socket"
    if {[info exists state(-querychannel)]} {
        catch {seek $state(-querychannel) [expr {-$state(querylength)}] current}
    }
    if {[catch {OpenSocket $token} err opts]} {
        Failed $token $err $opts
    }
    return 1
}

# The end of the body: decodes it and finishes with STATUS, which is eof
# for a body that is not complete. A body that does not decode is an
# error.
proc http::Done {token {status ok}} {
    variable $token
    upvar 0 $token state
    if {[catch {
        set body $state(body)
        # An empty body has no coding to undo: the reply to a HEAD, or
        # a reply with the length 0.
        switch -- [expr {$body eq "" ? "" : $state(coding)}] {
            gzip - x-gzip {set body [zlib gunzip $body]}
            deflate {
                if {[catch {zlib decompress $body} d]} {set d [zlib inflate $body]}
                set body $d
            }
            compress - x-compress {set body [zlib decompress $body]}
        }
        if {!$state(binary)} {
            set enc [CharsetToEncoding $state(charset)]
            if {$enc ne "binary"} {catch {set body [encoding convertfrom $enc $body]}}
        }
        if {[info exists state(-channel)] && !($state(coding) in {"" identity} && $state(binary))} {
            puts -nonewline $state(-channel) $body
            set body ""
        }
        set state(body) $body
    } err]} {
        Finish $token $err
        return
    }
    set state(status) $status
    Step F $token "end of response body"
    Finish $token
}

# The stack and the code of the last error. The global variables do not
# exist before the first error of the interpreter.
proc http::LastError {} {
    global errorInfo errorCode
    return [list [expr {[info exists errorInfo] ? $errorInfo : ""}] \
        [expr {[info exists errorCode] ? $errorCode : "NONE"}]]
}

# Ends the request: keeps or closes the socket, sets the status, and
# calls -command. With an error, the status is error.
proc http::Finish {token {errormsg ""}} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} return
    if {$errormsg ne ""} {
        set state(error) [list $errormsg {*}[LastError]]
        set state(status) error
    }
    catch {after cancel $state(after)}
    if {$state(status) ni {"" ok}} {Step X $token "end of request ($state(status))"}
    if {$state(sock) ne ""} {
        set sock $state(sock)
        unset -nocomplain ::http::sockOwner($sock)
        catch {fileevent $sock readable {}}
        catch {fileevent $sock writable {}}
        if {$state(status) eq "ok" && $state(-keepalive) && [KeepOpen $token]} {
            KeepSocket $token
        } else {
            CloseSocket $token
        }
        set state(sock) ""
    } else {
        # A request in a queue leaves it.
        variable socketQueue
        if {[info exists socketQueue($state(key))]} {
            set i [lsearch -exact $socketQueue($state(key)) $token]
            if {$i >= 0} {
                set socketQueue($state(key)) [lreplace $socketQueue($state(key)) $i $i]
                # A request that did not go out has no method, as in Tcl.
                set state(method) ""
            }
        }
        PassTurn $token
    }
    if {$state(status) eq ""} {set state(status) ok}
    if {[info exists state(-command)] && ![info exists state(done)]} {
        set state(done) 1
        if {[catch {uplevel #0 [concat $state(-command) [list $token]]} err]} {
            if {$errormsg eq "" && [array exists state]} {
                set state(error) [list $err {*}[LastError]]
                set state(status) error
            }
        }
    }
}

# 1 when the socket of a complete reply can serve the next request.
proc http::KeepOpen {token} {
    variable $token
    upvar 0 $token state
    if {![string match HTTP/1.1* $state(http)]} {return 0}
    if {"close" in $state(connection)} {return 0}
    if {$state(state) eq "eof"} {return 0}
    # The server answered before the end of the body of a POST: the rest
    # of that body cannot go out now.
    if {[info exists state(posterror)] || [info exists state(shortquery)] || $state(queryoffset) < $state(querylength)} {return 0}
    if {[Stale $state(sock)]} {return 0}
    return 1
}

# 1 when an idle socket cannot serve a request: the server closed it, or
# sent bytes that belong to no request. The read does not block. `chan
# pending` does not count the decoded bytes of a TLS channel.
proc http::Stale {sock} {
    return [expr {[catch {read $sock 1} data] || $data ne "" || [eof $sock]}]
}

# Keeps the persistent socket for the next request of the queue. With
# TEST_EOF 0, a readable event on an idle socket closes it, as the
# server closed it. httpPipeline.test sets TEST_EOF 1 here, so that a
# request goes out on a socket that the server closed (Retry).
proc http::KeepSocket {token} {
    variable $token
    upvar 0 $token state
    variable testEof
    set TEST_EOF 0
    set testEof $TEST_EOF
    set key $state(key)
    set sock $state(sock)
    set next [NextRequest $key]
    if {$next ne ""} {
        variable $next
        upvar 0 $next nstate
        set nstate(sock) $sock
        set ::http::sockOwner($sock) $next
        set nstate(reusing) 1
        after idle [list http::Connected $next]
        return
    }
    if {!$TEST_EOF} {
        fileevent $sock readable [list http::IdleEvent $key $sock]
    }
}

# The server closed an idle persistent socket, or sent data with no
# request.
proc http::IdleEvent {key sock} {
    variable socketMap
    variable socketBusy
    fileevent $sock readable {}
    catch {close $sock}
    if {[info exists socketMap($key)] && $socketMap($key) eq $sock} {
        unset socketMap($key)
        unset -nocomplain socketBusy($key)
    }
}

# Takes the next request from the queue of a persistent socket and marks
# the socket as busy with it, so that a request that starts before the
# next one runs goes in the queue. Gives "" for an empty queue. It skips
# a request whose array the script unset.
proc http::NextRequest {key} {
    variable socketBusy
    variable socketQueue
    set next ""
    while {[info exists socketQueue($key)] && [llength $socketQueue($key)]} {
        set next [lindex $socketQueue($key) 0]
        set socketQueue($key) [lrange $socketQueue($key) 1 end]
        if {[array exists $next]} break
        set next ""
    }
    set socketBusy($key) $next
    return $next
}

# After the end of a request that had the turn of its persistent socket,
# with that socket closed or not open yet: the next request of the queue
# opens a new one.
proc http::PassTurn {token} {
    variable $token
    upvar 0 $token state
    variable socketBusy
    variable socketQueue
    set key $state(key)
    if {![info exists socketBusy($key)] || $socketBusy($key) ne $token} return
    if {$state(status) in {eof timeout error} && [info exists socketQueue($key)]} {
        # The requests that wait must not go out after a request that
        # failed. After http::reset they do, as in Tcl.
        set waiting $socketQueue($key)
        set socketQueue($key) {}
        foreach next $waiting {
            if {![array exists $next]} continue
            set ${next}(method) ""
            after idle [list http::reset $next eof]
        }
    }
    set next [NextRequest $key]
    if {$next ne ""} {after idle [list http::OpenQueued $next]}
}

# The script unset the array of a request that had the turn of a
# persistent socket, with no reset: the turn goes to the next request.
# The socket closes, because the reply to the lost request can still come.
# A socket that Finish gave back is not of the token, and stays open.
proc http::Gone {token {sock ""}} {
    variable socketBusy
    variable socketMap
    variable sockOwner
    if {[info exists sockOwner($sock)] && $sockOwner($sock) eq $token} {
        unset sockOwner($sock)
        catch {close $sock}
    }
    foreach key [array names socketBusy] {
        if {$socketBusy($key) ne $token} continue
        if {[info exists socketMap($key)]} {
            unset -nocomplain sockOwner($socketMap($key))
            catch {close $socketMap($key)}
            unset socketMap($key)
        }
        set next [NextRequest $key]
        if {$next ne ""} {after idle [list http::OpenQueued $next]}
    }
}

# Closes the socket of a request. The next request in the queue of a
# persistent socket opens a new one.
proc http::CloseSocket {token} {
    variable $token
    upvar 0 $token state
    variable socketMap
    set sock $state(sock)
    catch {close $sock}
    set key $state(key)
    if {[info exists socketMap($key)] && $socketMap($key) eq $sock} {
        unset socketMap($key)
    }
    PassTurn $token
}

proc http::OpenQueued {token} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} {
        Gone $token
        return
    }
    if {$state(status) ne ""} return
    if {[catch {OpenSocket $token} err opts]} {
        Failed $token $err $opts
    }
}

proc http::reset {token {why reset}} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} return
    if {$state(status) ne ""} return
    set state(status) $why
    Finish $token
}

proc http::wait {token} {
    variable $token
    upvar 0 $token state
    if {![info exists state(status)] || $state(status) eq ""} {
        vwait ${token}(status)
    }
    return [status $token]
}

proc http::data {token} {
    variable $token
    upvar 0 $token state
    return $state(body)
}

proc http::status {token} {
    variable $token
    upvar 0 $token state
    if {![info exists state(status)]} {return error}
    return $state(status)
}

proc http::code {token} {
    variable $token
    upvar 0 $token state
    return $state(http)
}

proc http::ncode {token} {
    variable $token
    upvar 0 $token state
    if {[regexp {[0-9]{3}} $state(http) code]} {return $code}
    return $state(http)
}

proc http::size {token} {
    variable $token
    upvar 0 $token state
    return $state(currentsize)
}

proc http::metaValue {token header} {
    variable $token
    upvar 0 $token state
    set header [string tolower $header]
    set out {}
    foreach {k v} $state(meta) {
        if {$k eq $header} {lappend out $v}
    }
    return [join $out {, }]
}

# The response headers: all of them as a dict-like list, or the pairs of
# one header name.
proc http::meta {token args} {
    variable $token
    upvar 0 $token state
    if {[llength $args] > 1} {
        return -code error {usage: ::http::responseHeaders token ?headerName?}
    }
    if {[llength $args] == 0} {return $state(meta)}
    set header [string tolower [lindex $args 0]]
    set out {}
    foreach {k v} $state(meta) {
        if {$k eq $header} {lappend out $k $v}
    }
    return $out
}

proc http::requestHeaders {token args} {
    variable $token
    upvar 0 $token state
    if {[llength $args] == 0} {return $state(requestHeaders)}
    set header [string tolower [lindex $args 0]]
    set out {}
    foreach {k v} $state(requestHeaders) {
        if {$k eq $header} {lappend out $k $v}
    }
    return $out
}

proc http::requestHeaderValue {token header} {
    variable $token
    upvar 0 $token state
    set out {}
    foreach {k v} $state(requestHeaders) {
        if {$k eq [string tolower $header]} {lappend out $v}
    }
    return [join $out {, }]
}

proc http::responseHeaders {token args} {meta $token {*}$args}
proc http::responseHeaderValue {token header} {metaValue $token $header}
proc http::responseLine {token} {code $token}
proc http::responseCode {token} {ncode $token}

proc http::error {token} {
    variable $token
    upvar 0 $token state
    if {[info exists state(error)]} {return $state(error)}
    return
}

proc http::cleanup {token} {
    variable $token
    upvar 0 $token state
    if {![array exists state]} return
    if {$state(status) eq ""} {reset $token}
    unset state
}

package provide http 2.10.2
