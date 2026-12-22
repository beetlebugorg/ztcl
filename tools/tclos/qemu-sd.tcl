# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The SD card test of the Tcl OS (ztcl#2573): boots an image built with
# -Dtclos-sd-test=true in QEMU raspi3b with a card, and checks the lines
# of the UART. The image attaches the card, reads block 2049, and detaches
# the card, three times, and it prints the CRC-32 of each block.
#
#   zig build tclos -Dtclos-sd-test=true -Dtclos-qemu-exit=true
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/tclos/qemu-sd.tcl ?IMAGE?
#
# The test runs with two cards: 128 MiB (SDSC, byte addresses) and 4 GiB
# (SDHC, block addresses). A card is a sparse file with a known pattern in
# block 2049. `timeout` stops QEMU after 30 seconds. QEMU has no window.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set img [file join $root zig-out tclos pizero2w kernel8.img]
if {[llength $argv] > 0} {set img [lindex $argv 0]}

if {[auto_execok qemu-system-aarch64] eq ""} {
    puts stderr "qemu-sd.tcl: no qemu-system-aarch64 on the PATH"
    exit 2
}
if {![file exists $img]} {
    puts stderr "qemu-sd.tcl: no image $img: run zig build tclos -Dtclos-sd-test=true -Dtclos-qemu-exit=true"
    exit 2
}

set block 2049
set data [string range [string repeat "ztcl sd block $block\n" 40] 0 511]
set crc [format %08x [zlib crc32 $data]]
set want {}
for {set i 1} {$i <= 3} {incr i} {
    lappend want "tclos: sd round $i: block $block crc32 $crc"
}

set dir [run::tmpdir ztcl-tclos-sd]
set failed 0
foreach {name mib} {SDSC 128 SDHC 4096} {
    set card [file join $dir card.img]
    set f [open $card w]
    fconfigure $f -translation binary
    seek $f [expr {$block * 512}]
    puts -nonewline $f $data
    chan truncate $f [expr {$mib * 1024 * 1024}]
    close $f
    set code 0
    if {[catch {exec timeout 30 qemu-system-aarch64 -M raspi3b -kernel $img \
            -drive file=$card,if=sd,format=raw -serial stdio -display none \
            -monitor none -semihosting -no-reboot 2>@1} got opts]} {
        set code [lindex [dict get $opts -errorcode] 2]
        if {$code eq ""} {set code 1}
    }
    set got [string map {\r ""} $got]
    set lines [lsearch -all -inline [split $got \n] "tclos: sd *"]
    if {$code != 0 || $lines ne $want} {
        puts "FAIL: $name card of $mib MiB: QEMU exited with $code"
        puts "--- expected\n[join $want \n]\n--- got\n$got"
        set failed 1
    } else {
        puts "ok: $name card of $mib MiB, 3 rounds"
    }
}
file delete -force $dir
exit $failed
