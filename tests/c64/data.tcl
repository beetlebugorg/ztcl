# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# copy and fill with literal addresses above 32767, raster on and off,
# and data with peekw. The data goes in place at the load, so no write
# of the script reaches it first.
# boards: c64
namespace import ztcl::board::*
fill 0xc400 300 7
poke 0xc400 1
copy 0xc600 0xc400 3
set a -15360
copy [expr {$a + 1024}] $a 2
puts "[peek 0xc600] [peek 0xc601] [peek 0xc602] [peek 0xc52b] [peek 0xc52c] [peek 0xc800] [peek 0xc801]"
poke 0xc100 1
poke 0xc101 0x20
poke 0xc102 0xd0
poke 0xc103 5
raster on 0xc100
raster off
puts "[peek 788] [peek 789]"
data 0xc900 {0x34 0x12 0xff 0xff 0x00 0x80}
set b -14080
puts "[peekw 0xc900] [peekw 0xc902] [peekw [expr {$b + 4}]]"
