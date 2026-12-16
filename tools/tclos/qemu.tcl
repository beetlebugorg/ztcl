# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The boot test of the Tcl OS (ztcl#2440): boots kernel8.img in QEMU
# raspi3b, the machine of the BCM2837, and compares the output of the
# UART with the expected output of the script in the image.
#
#   zig build tclos -Dtclos-qemu-exit=true
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/tclos/qemu.tcl ?IMAGE? ?EXPECTED?
#
# IMAGE is zig-out/tclos/pizero2w/kernel8.img by default, and EXPECTED is
# tests/tclos/hello.out. The image ends QEMU with the semihosting call
# SYS_EXIT, so QEMU runs with -semihosting. `timeout` stops QEMU after
# 30 seconds if the image does not end. The first line of the UART is the
# banner of the image. The test fails when QEMU exits with a code other
# than 0, when the banner is absent, or when the other lines differ.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set img [file join $root zig-out tclos pizero2w kernel8.img]
set want [file join $root tests tclos hello.out]
if {[llength $argv] > 0} {set img [lindex $argv 0]}
if {[llength $argv] > 1} {set want [lindex $argv 1]}

if {[auto_execok qemu-system-aarch64] eq ""} {
    puts stderr "qemu.tcl: no qemu-system-aarch64 on the PATH"
    exit 2
}
if {![file exists $img]} {
    puts stderr "qemu.tcl: no image $img: run zig build tclos -Dtclos-qemu-exit=true"
    exit 2
}

set cmd [list timeout 30 qemu-system-aarch64 -M raspi3b -kernel $img \
    -serial stdio -display none -monitor none -semihosting -no-reboot]
set code 0
if {[catch {exec {*}$cmd 2>@1} got opts]} {
    set code [lindex [dict get $opts -errorcode] 2]
    if {$code eq ""} {set code 1}
}
set got [string map {\r ""} $got]
set f [open $want]
set exp [read $f]
close $f
if {$code != 0} {
    puts "FAIL: QEMU exited with $code"
    puts $got
    exit 1
}
set rest [join [lrange [split $got \n] 1 end] \n]
if {![string match "tclos: ztcl * on pizero2w" [lindex [split $got \n] 0]]} {
    puts "FAIL: no banner"
    puts $got
    exit 1
}
if {[string trimright $rest] ne [string trimright $exp]} {
    puts "FAIL: the output differs"
    puts "--- expected\n$exp--- got\n$got"
    exit 1
}
puts "ok: [llength [split [string trimright $exp] \n]] lines"
