# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The script of the start test of the Tcl OS (ztcl#2440): the work of
# hello.tcl with no wait. The image writes the time of each stage of its
# start on the UART (src/uk/pi/stages.zig).
#
#   zig build tclos -Dtclos-boot-test=true -Dtclos-script=tests/tclos/start.tcl
#   qemu-system-aarch64 -M raspi3b -icount shift=0 -serial stdio -display none \
#       -kernel zig-out/tclos/pizero2w/kernel8.img \
#       -drive file=CARD,if=sd,format=raw -device usb-kbd,port=1
#
# With -icount shift=0, an instruction takes 1 ns of the time of the
# counter. CARD has an MBR and a FAT32 partition of more than 256 MB: the
# first start makes TCLOS.DAT on it, so measure the second one.
puts "ztcl on bare metal"
proc fib {n} { expr {$n < 2 ? $n : [fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]} }
puts "fib 20 = [fib 20]"
set d [dict create a 1 b 2]
dict incr d b 40
puts "dict: $d"
puts [lsort -integer {5 3 11 7}]
puts [string map {bare metal} "on bare"]
puts [clock format 86400 -gmt 1 -format %Y-%m-%d]
