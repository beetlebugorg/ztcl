# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The framebuffer test of the Tcl OS (ztcl#2440): boots an image built
# with -Dtclos-fb-test=true in QEMU raspi3b, waits for the line
# "tclos: fb ... ready" on the UART, takes a picture of the screen with
# the monitor command screendump, and compares it with the test pattern
# of src/tclos.zig: eight vertical bars on 800 by 480 pixels.
#
#   zig build tclos -Dtclos-fb-test=true
#   zig-out/bin/ztcl --allow file,channels,exec,env,event --tclsh tools/tclos/qemu-fb.tcl ?IMAGE?
#
# The UART goes to a file and the monitor to the standard input of QEMU.
# The test fails after 30 seconds with no ready line, or when a pixel
# differs. It prints the CRC-32 of the picture.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set img [file join $root zig-out tclos pizero2w kernel8.img]
if {[llength $argv] > 0} {set img [lindex $argv 0]}

if {[auto_execok qemu-system-aarch64] eq ""} {
    puts stderr "qemu-fb.tcl: no qemu-system-aarch64 on the PATH"
    exit 2
}
set dir [run::tmpdir ztcl-tclos-fb]
set uart [file join $dir uart.txt]
set dump [file join $dir screen.ppm]

proc finish {code msg} {
    global q dir
    if {[info exists q]} {
        catch {puts $q quit; flush $q}
        catch {close $q}
    }
    file delete -force $dir
    puts $msg
    exit $code
}

set q [open |[list timeout 30 qemu-system-aarch64 -M raspi3b -kernel $img \
    -serial file:$uart -display none -monitor stdio -no-reboot 2>@1] r+]
fconfigure $q -buffering line -blocking 0

# The ready line, in 30 seconds at most.
set ready ""
for {set i 0} {$i < 150} {incr i} {
    after 200
    catch {read $q}
    if {[file exists $uart]} {
        set text [string map {\r ""} [run::read $uart]]
        if {[regexp {tclos: fb (\d+)x(\d+) (\w+) ready} $text ready w h fmt]} break
        if {[string match "*tclos: no framebuffer*" $text] || [string match "*panic*" $text]} {
            finish 1 "FAIL: the image failed\n$text"
        }
    }
}
if {$ready eq ""} {finish 1 "FAIL: no ready line in 30 seconds"}

puts $q "screendump $dump -f ppm"
flush $q
set size -1
for {set i 0} {$i < 50} {incr i} {
    after 100
    catch {read $q}
    if {[file exists $dump] && [file size $dump] == $size && $size > 0} break
    if {[file exists $dump]} {set size [file size $dump]}
}
if {![file exists $dump]} {finish 1 "FAIL: no screendump"}
set data [run::readBinary $dump]

# A P6 header: the magic, the width, the height, and the maximum value,
# then one byte of space.
if {![regexp -indices {^P6\s+(\d+)\s+(\d+)\s+(\d+)\s} $data all]} {finish 1 "FAIL: the picture is not a PPM file"}
regexp {^P6\s+(\d+)\s+(\d+)\s+(\d+)\s} $data -> pw ph pmax
if {$pw != 800 || $ph != 480} {finish 1 "FAIL: the picture is ${pw}x$ph, not 800x480"}
set pixels [string range $data [expr {[lindex $all 1] + 1}] end]

# The expected picture: the bar of column x is x * 8 / width.
set bars {{255 255 255} {255 255 0} {0 255 255} {0 255 0} {255 0 255} {255 0 0} {0 0 255} {0 0 0}}
set row ""
for {set x 0} {$x < $pw} {incr x} {
    append row [binary format c3 [lindex $bars [expr {min(7, $x * 8 / $pw)}]]]
}
set want [string repeat $row $ph]
if {$pixels ne $want} {
    for {set i 0} {$i < [string length $want]} {incr i 3} {
        if {[string range $pixels $i $i+2] ne [string range $want $i $i+2]} break
    }
    binary scan [string range $pixels $i $i+2] cu3 got
    binary scan [string range $want $i $i+2] cu3 exp
    set p [expr {$i / 3}]
    finish 1 "FAIL: pixel [expr {$p % $pw}],[expr {$p / $pw}] is {$got}, not {$exp} ($fmt)"
}
finish 0 "ok: ${pw}x$ph $fmt, crc32 [format %08x [zlib crc32 $pixels]]"
