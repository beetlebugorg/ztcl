# Opens COUNT TLS 1.3 connections. Each one does a full handshake, reads
# 1 MiB to the end, and closes.
# Tcl 8.6 has no TLS in its core, so this uses the tcltls package.
lassign $argv port cafile count
package require tls
set total 0
for {set i 0} {$i < $count} {incr i} {
    set s [tls::socket -servername localhost -cafile $cafile -require 1 \
        -tls1 0 -tls1.1 0 -tls1.2 0 -tls1.3 1 127.0.0.1 $port]
    fconfigure $s -translation binary
    incr total [string length [read $s]]
    close $s
}
puts $total
