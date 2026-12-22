# The tls package 1.7.22: the commands of the C extension tcltls, as
# its manual page tls.n describes them, over the module ztcl::tls.
# src/tcllib.zig has this file (ztcl#1491).
#
# tls::socket opens the TCP connection and runs the TLS 1.3 handshake
# of ztcl::tls before it returns. tls::import starts TLS on a socket
# that is open already (STARTTLS). The options of tcltls map to the
# options of ztcl::tls: -servername, -alpn, -cafile and -cadir (read
# into -cadata), and -request and -require (-verify). An option that
# ztcl::tls cannot keep is an error, so a script never gets less
# security than it asked for: TLS 1.0, 1.1, and 1.2 alone, the cipher
# lists of OpenSSL, client certificates, a server, and the callbacks.
#
# The chain and the host name of the server are checked by default,
# with the store of the system. tcltls checks them only with -require
# 1. Here -require 0 or -request 0 turns the check off.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tls

namespace eval ::tls {
    variable defaults {}
    # The command that opens the TCP socket. The package http sets it for
    # a request through a proxy (http::register).
    variable socketCmd ::socket
    namespace export socket import handshake status connection \
        ciphers protocols version init unimport
}

# The options of ztcl::tls for the options of tcltls `opts`. `cmd` is
# the name of the caller, for the errors.
proc ::tls::Map {cmd opts} {
    variable defaults
    set opts [concat $defaults $opts]
    if {[llength $opts] % 2} {
        return -code error -errorcode {TLS OPTION} "$cmd: value for \"[lindex $opts end]\" missing"
    }
    set out {}
    set verify 1
    set cadata {}
    foreach {opt value} $opts {
        switch -exact -- $opt {
            -servername {lappend out -servername $value}
            -alpn {lappend out -alpn $value}
            -autoservername - -usesystemdefaultcas {
                # ztcl::tls always sends the name of the host, and the
                # store of the system is the default.
            }
            -request - -require {
                if {![string is boolean -strict $value]} {
                    return -code error -errorcode {TLS OPTION} "$cmd: expected boolean value but got \"$value\""
                }
                if {!$value} {set verify 0}
            }
            -cafile {
                set f [open $value r]
                append cadata [read $f] \n
                close $f
            }
            -cadir {
                foreach file [glob -nocomplain -directory $value -types f *] {
                    set f [open $file r]
                    append cadata [read $f] \n
                    close $f
                }
            }
            -ssl2 - -ssl3 - -tls1 - -tls1.1 {
                if {[string is true -strict $value]} {
                    return -code error -errorcode {TLS UNSUPPORTED} "$cmd: $opt is not supported: ztcl::tls has TLS 1.3 only"
                }
            }
            -tls1.2 {
                # TLS 1.3 is newer, and the server picks it.
            }
            -tls1.3 {
                if {![string is true -strict $value]} {
                    return -code error -errorcode {TLS UNSUPPORTED} "$cmd: -tls1.3 0 is not supported: ztcl::tls has TLS 1.3 only"
                }
            }
            -cipher - -ciphersuites - -certfile - -keyfile - -cert - -key -
            -password - -dhparams - -model - -command - -validatecommand -
            -vcmd - -server - -myaddr - -myport - -session_id - -post_handshake {
                return -code error -errorcode {TLS UNSUPPORTED} "$cmd: $opt is not supported by ztcl::tls"
            }
            default {
                return -code error -errorcode {TLS OPTION} "$cmd: bad option \"$opt\""
            }
        }
    }
    if {$cadata ne ""} {lappend out -cadata $cadata}
    if {!$verify} {lappend out -verify 0}
    return $out
}

# tls::socket ?options? host port
proc ::tls::socket {args} {
    if {"-server" in $args} {
        return -code error -errorcode {TLS UNSUPPORTED} "tls::socket: -server is not supported by ztcl::tls"
    }
    set args [lsearch -all -inline -not -exact $args -async]
    if {[llength $args] < 2} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "tls::socket ?options? host port"}
    }
    set opts [Map tls::socket [lrange $args 0 end-2]]
    variable socketCmd
    if {$socketCmd ne "::socket"} {
        if {"-servername" ni $opts} {lappend opts -servername [lindex $args end-1]}
        return [ztcl::tls import [{*}$socketCmd {*}[lrange $args end-1 end]] {*}$opts]
    }
    return [ztcl::tls socket {*}$opts {*}[lrange $args end-1 end]]
}

# tls::import channel ?options?
proc ::tls::import {chan args} {
    return [ztcl::tls import $chan {*}[Map tls::import $args]]
}

# The handshake of ztcl::tls runs before tls::socket and tls::import
# return.
proc ::tls::handshake {chan} {
    ztcl::tls status $chan
    return 1
}

# tls::status ?-local? channel: the certificate of the peer and the
# session. The client has no certificate, so -local gives the session.
proc ::tls::status {args} {
    set local 0
    if {[lindex $args 0] eq "-local"} {
        set local 1
        set args [lrange $args 1 end]
    }
    if {[llength $args] != 1} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "tls::status ?-local? channel"}
    }
    set d [ztcl::tls status [lindex $args 0]]
    if {$local} {
        return [dict filter $d key version cipher sbits alpn]
    }
    return $d
}

proc ::tls::connection {chan} {
    set d [ztcl::tls status $chan]
    return [list protocol [dict get $d version] cipher [dict get $d cipher] \
        alpn [dict get $d alpn] sbits [dict get $d sbits]]
}

proc ::tls::ciphers {{protocol tls1.3} {verbose 0} {supported 0}} {
    if {$protocol ne "tls1.3"} {
        return -code error -errorcode {TLS UNSUPPORTED} "tls::ciphers: protocol \"$protocol\" is not supported: ztcl::tls has TLS 1.3 only"
    }
    return {TLS_AES_128_GCM_SHA256 TLS_AES_256_GCM_SHA384 TLS_CHACHA20_POLY1305_SHA256}
}

proc ::tls::protocols {} {
    return {tls1.3}
}

proc ::tls::version {} {
    return {ztcl::tls TLS 1.3}
}

# tls::init ?options?: the default options of the next sockets.
proc ::tls::init {args} {
    variable defaults
    Map tls::init $args
    set defaults $args
    return
}

proc ::tls::unimport {chan} {
    return -code error -errorcode {TLS UNSUPPORTED} "tls::unimport is not supported by ztcl::tls"
}

package provide tls 1.7.22
