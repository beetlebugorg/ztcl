# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Prints the speed of the TLS record layer of ztcl (zig build tls-bench)
# for the native CPU and for the baseline CPU, and `openssl speed -evp`
# for the same AEADs on records of 16,384 bytes. openssl prints k as
# 1000 bytes per second.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/tls-bench.tcl

cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]
foreach cpu {native baseline} {
    puts "ztcl, -Dcpu=$cpu"
    catch {exec zig build tls-bench -Dcpu=$cpu 2>@1} out
    puts [string trimright $out \n]
}
puts [exec openssl version]
foreach a {aes-128-gcm aes-256-gcm chacha20-poly1305} {
    catch {exec openssl speed -evp $a -bytes 16384 -seconds 2 2>/dev/null} out
    puts [lindex [split [string trimright $out \n] \n] end]
}
