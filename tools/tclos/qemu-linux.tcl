# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The test of the memory of a program for Linux on core 2 (ztcl#2440): boots
# an image built with -Dtclos-linux-test=true in QEMU raspi3ap, the machine
# with the 512 MB of the Pi Zero 2 W. The image runs tests/tclos/program.zig
# one time for each test, and compares the exit code, the output, and the most
# memory (`linuxTest` in src/tclos.zig). It ends QEMU with the count of the
# failed tests.
#
#   zig build tclos -Dtclos-linux-test=true -Dtclos-qemu-exit=true
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/tclos/qemu-linux.tcl ?IMAGE?

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set img [file join $root zig-out tclos pizero2w kernel8.img]
if {[llength $argv] > 0} {set img [lindex $argv 0]}

if {[auto_execok qemu-system-aarch64] eq ""} {
    puts stderr "qemu-linux.tcl: no qemu-system-aarch64 on the PATH"
    exit 2
}
if {![file exists $img]} {
    puts stderr "qemu-linux.tcl: no image $img: run zig build tclos -Dtclos-linux-test=true -Dtclos-qemu-exit=true"
    exit 2
}
set code 0
if {[catch {exec timeout 60 qemu-system-aarch64 -M raspi3ap -kernel $img \
        -serial stdio -display none -monitor none -semihosting -no-reboot 2>@1} got opts]} {
    set code [lindex [dict get $opts -errorcode] 2]
    if {$code eq ""} {set code 1}
}
set got [string map {\r ""} $got]
set ok [lsearch -all -inline [split $got \n] "tclos: linux *: ok"]
if {$code != 0 || [llength $ok] != 8} {
    puts "FAIL: QEMU exited with $code, and [llength $ok] of 8 tests passed"
    puts $got
    exit 1
}
puts "ok: 8 tests of a program for Linux"
