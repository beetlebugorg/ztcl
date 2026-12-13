# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the ztcl TLS client against `openssl s_server` on 127.0.0.1.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl [--quick] client
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl socket
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl [--quick] server
#
# Run it in the root folder of the project. The script makes a CA and a
# leaf for each key kind (P-256, P-384, Ed25519, RSA 2048) with
# `openssl`, in a temporary folder. The client must connect for each key
# kind, each suite, and each group, with ALPN, and with a
# HelloRetryRequest. It must refuse a wrong host name, a leaf of an
# unknown CA, and an expired leaf. --quick runs each suite and each group
# with the P-256 key only, and each key kind with the default suite and
# group. `socket` runs the same server checks with the `ztcl::tls socket`
# command of zig-out/bin/ztcl. `server` runs the server of tls-interop
# with each key kind but RSA (task 24), and connects with `openssl
# s_client` and `curl` for each suite, each group, ALPN, and a
# HelloRetryRequest. A TLS 1.2 client must fail.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set quick 0
if {[lindex $argv 0] eq "--quick"} {
    set quick 1
    set argv [lrange $argv 1 end]
}
set mode [lindex $argv 0]
if {$mode ni {client socket server}} {
    puts stderr "usage: tools/test/tls-interop.tcl \[--quick\] client|socket|server"
    exit 2
}
set exe [expr {$tcl_platform(platform) eq "windows" ? ".exe" : ""}]
set bin [file join $root zig-out bin tls-interop$exe]
set ztcl [file join $root zig-out bin ztcl$exe]
# The null device of the host.
set null [expr {$tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}]
if {$mode ne "socket"} {
    exec zig build tls-interop >$null
} else {
    exec zig build >$null
}
set tmp [run::tmpdir tls-interop]
set pid ""
proc stopServer {} {
    if {$::pid ne ""} {
        if {$::tcl_platform(platform) eq "windows"} {
            catch {exec taskkill /F /PID $::pid >$::null 2>$::null}
        } else {
            catch {exec kill $::pid 2>/dev/null}
        }
        set ::pid ""
    }
}
proc done {code} {
    stopServer
    cd /
    file delete -force $::tmp
    exit $code
}
cd $tmp
proc write {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}
write ca.cnf "\[v3\]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n\[req\]\ndistinguished_name=d\n\[d\]\n"
write leaf.ext "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost.test\n"
proc key {kind path} {
    switch $kind {
        p256 {set a {-algorithm EC -pkeyopt ec_paramgen_curve:P-256}}
        p384 {set a {-algorithm EC -pkeyopt ec_paramgen_curve:P-384}}
        ed25519 {set a {-algorithm ED25519}}
        rsa {set a {-algorithm RSA -pkeyopt rsa_keygen_bits:2048}}
    }
    exec openssl genpkey {*}$a -out $path 2>$::null
}
proc quiet {args} {exec {*}$args 2>$::null}
key p256 ca.key
quiet openssl req -x509 -new -key ca.key -subj /CN=interop-ca -days 30 -extensions v3 -config ca.cnf -out ca.pem
key p256 other.key
quiet openssl req -x509 -new -key other.key -subj /CN=other-ca -days 30 -extensions v3 -config ca.cnf -out other.pem
foreach k {p256 p384 ed25519 rsa} {
    key $k $k.key
    quiet openssl req -new -key $k.key -subj /CN=localhost.test -config ca.cnf -out $k.csr
    quiet openssl x509 -req -in $k.csr -CA ca.pem -CAkey ca.key -days 30 -extfile leaf.ext -out $k.pem
}
# -not_before and -not_after are in OpenSSL 3.4 and later.
set expired 1
if {[catch {quiet openssl x509 -req -in p256.csr -CA ca.pem -CAkey ca.key -not_before 20200101000000Z -not_after 20210101000000Z -extfile leaf.ext -out expired.pem}]} {set expired 0}

set port [expr {20000 + [pid] % 20000}]
set pass 0
set fail 0
# expect ok|fail NAME CA HOST [client options]
proc expect {want name ca host args} {
    lassign [run::capture $::bin $::port $ca $host {*}$args] rc out
    set got [expr {$rc == 0 ? "ok" : "fail"}]
    if {$got eq $want} {
        incr ::pass
        puts "pass $name: $out"
    } else {
        incr ::fail
        puts "FAIL $name: want $want, got: $out"
    }
}
# serve increments the port before it starts the server: keep the
# variable in step.
proc serve {cert keyf args} {
    startAndWait ACCEPT s_server openssl s_server -tls1_3 -www -accept [incr ::port] -cert $cert -key $keyf {*}$args
}
proc startAndWait {word what args} {
    stopServer
    file delete server.log
    set ::pid [exec {*}$args <$::null >& server.log &]
    set i 0
    while {1} {
        if {[file exists server.log] && [string first $word [run::read server.log]] >= 0} break
        incr i
        if {$i > 50} {
            puts "$what did not start"
            puts [run::read server.log]
            done 1
        }
        after 100
    }
}

if {$mode eq "server"} {
    # ours KEY [server options]: the server of tls-interop on a new port.
    proc ours {k args} {
        write srv.pem [run::read $k.pem][run::read $k.key]
        startAndWait listening "tls-interop server" $::bin server [incr ::port] srv.pem {*}$args
    }
    # check ok|fail NAME WANT COMMAND...: the output of the command must
    # have WANT for ok, and must not for fail.
    proc check {want name text args} {
        lassign [run::capture -in "GET / HTTP/1.0\r\n\r\n" {*}$args] - out
        set got [expr {[string first $text $out] >= 0 ? "ok" : "fail"}]
        if {$got eq $want} {
            incr ::pass
            puts "pass $name"
        } else {
            incr ::fail
            puts "FAIL $name: want $want, got: [run::tail $out 3]"
        }
    }
    proc sc {args} {
        list timeout 10 openssl s_client -tls1_3 -connect 127.0.0.1:$::port -servername localhost.test -CAfile ca.pem -verify_return_error -quiet {*}$args
    }
    proc cu {args} {
        list timeout 10 curl -s --tlsv1.3 --cacert ca.pem --resolve localhost.test:$::port:127.0.0.1 {*}$args https://localhost.test:$::port/
    }
    foreach k {p256 p384 ed25519} {
        ours $k
        check ok "s_client key $k" sni=localhost.test {*}[sc]
        check ok "curl key $k" sni=localhost.test {*}[cu]
        if {$quick && $k ne "p256"} continue
        foreach s {TLS_AES_128_GCM_SHA256:aes_128_gcm_sha256 TLS_AES_256_GCM_SHA384:aes_256_gcm_sha384 TLS_CHACHA20_POLY1305_SHA256:chacha20_poly1305_sha256} {
            lassign [split $s :] cs name
            check ok "s_client key $k suite $cs" suite=$name {*}[sc -ciphersuites $cs]
        }
        foreach g {X25519 P-256 P-384} {
            check ok "s_client key $k group $g" sni=localhost.test {*}[sc -groups $g]
        }
    }
    ours p256 --alpn h2
    check ok "s_client alpn" alpn=h2 {*}[sc -alpn h2,http/1.1]
    # curl offers h2 and http/1.1, and speaks HTTP/2 after h2.
    ours p256 --alpn http/1.1
    check ok "curl alpn" alpn=http/1.1 {*}[cu]
    # openssl sends an X25519 share only, and the server has P-384 only.
    ours p256 --group secp384r1
    check ok "s_client HelloRetryRequest" sni=localhost.test {*}[sc -groups X25519:P-384]
    check ok "curl HelloRetryRequest" sni=localhost.test {*}[cu --curves X25519:P-384]
    # The server takes the hybrid post-quantum group when its list has it.
    ours p256 --group x25519_ml_kem768
    check ok "s_client X25519MLKEM768" sni=localhost.test {*}[sc -groups X25519MLKEM768]
    check fail "TLS 1.2 client" sni=localhost.test timeout 10 curl -s --tls-max 1.2 --cacert ca.pem --resolve localhost.test:$port:127.0.0.1 https://localhost.test:$port/
    if {[string first protocol_version [run::read server.log]] >= 0} {
        incr pass
        puts "pass TLS 1.2 client gets protocol_version"
    } else {
        incr fail
        puts "FAIL TLS 1.2 client: no protocol_version alert"
    }
    puts "$pass pass, $fail fail"
    done [expr {$fail != 0}]
}
if {$mode eq "socket"} {
    # tcl NAME WANT SCRIPT: the script gets $port and $ca, and its last
    # line of output must be WANT.
    proc tcl {name want script} {
        write case.tcl "package require ztcl::tls\nset port $::port\nset f \[open ca.pem\]\nset ca \[read \$f\]\nclose \$f\n$script\n"
        lassign [run::capture $::ztcl --allow socket,channels,file case.tcl] - out
        set out [lindex [split $out \n] end]
        if {$out eq $want} {
            incr ::pass
            puts "pass $name: $out"
        } else {
            incr ::fail
            puts "FAIL $name: want $want, got: $out"
        }
    }
    set get {set s [ztcl::tls socket -servername localhost.test -cadata $ca 127.0.0.1 $port]
puts -nonewline $s "GET / HTTP/1.0\r\n\r\n"
flush $s
set line [gets $s]
read $s
close $s
puts $line}
    foreach k {p256 p384 ed25519 rsa} {
        serve $k.pem $k.key
        tcl "key $k" "HTTP/1.0 200 ok" $get
    }
    serve p256.pem p256.key -alpn h2,http/1.1
    tcl alpn "HTTP/1.0 200 ok" [string map {-cadata "-alpn {h2 http/1.1} -cadata"} $get]
    tcl "wrong host" "ZTCL TLS CERTIFICATE HostName" {catch {ztcl::tls socket -servername other.test -cadata $ca 127.0.0.1 $port} m o; puts [dict get $o -errorcode]}
    tcl "unknown CA" "ZTCL TLS CERTIFICATE UnknownIssuer" {set f [open other.pem]; set o2 [read $f]; close $f; catch {ztcl::tls socket -servername localhost.test -cadata $o2 127.0.0.1 $port} m o; puts [dict get $o -errorcode]}
    tcl "no verify" "HTTP/1.0 200 ok" [string map {{-cadata $ca} {-verify 0}} $get]
    tcl "large write" "HTTP/1.0 200 ok" [string map [list {GET / HTTP/1.0\r\n} {GET / HTTP/1.0\r\nX: [string repeat a 40000]\r\n}] $get]
    if {$expired} {
        serve expired.pem p256.key
        tcl "expired leaf" "ZTCL TLS CERTIFICATE Expired" {catch {ztcl::tls socket -servername localhost.test -cadata $ca 127.0.0.1 $port} m o; puts [dict get $o -errorcode]}
    }
    puts "$pass pass, $fail fail"
    done [expr {$fail != 0}]
}
foreach k {p256 p384 ed25519 rsa} {
    serve $k.pem $k.key
    expect ok "key $k" ca.pem localhost.test
}
serve p256.pem p256.key -ciphersuites TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256 -groups X25519MLKEM768:X25519:P-256:P-384
foreach s {aes_128_gcm_sha256 aes_256_gcm_sha384 chacha20_poly1305_sha256} {
    expect ok "suite $s" ca.pem localhost.test --suite $s
}
foreach g {x25519_ml_kem768 x25519 secp256r1 secp384r1} {
    expect ok "group $g" ca.pem localhost.test --group $g
}
# The client sends a share for X25519MLKEM768 by default.
serve p256.pem p256.key -groups X25519MLKEM768
expect ok "X25519MLKEM768 with no HelloRetryRequest" ca.pem localhost.test
serve p256.pem p256.key -alpn h2,http/1.1
expect ok alpn ca.pem localhost.test --alpn h2
# The client sends X25519MLKEM768 and X25519 shares, and the server
# asks for P-384.
serve p256.pem p256.key -groups P-384
expect ok HelloRetryRequest ca.pem localhost.test
serve p256.pem p256.key
expect fail "wrong host" ca.pem other.test
expect fail "unknown CA" other.pem localhost.test
if {$expired} {
    serve expired.pem p256.key
    expect fail "expired leaf" ca.pem localhost.test
} else {
    puts "skip expired leaf: this openssl has no -not_before"
}
if {!$quick} {
    foreach k {p384 ed25519 rsa} {
        serve $k.pem $k.key -ciphersuites TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256
        foreach s {aes_128_gcm_sha256 aes_256_gcm_sha384 chacha20_poly1305_sha256} {
            foreach g {x25519 secp256r1 secp384r1} {
                expect ok "key $k suite $s group $g" ca.pem localhost.test --suite $s --group $g
            }
        }
    }
}
puts "$pass pass, $fail fail"
done [expr {$fail != 0}]
