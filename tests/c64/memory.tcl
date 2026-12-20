# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# peek and poke: a literal address, an int address, and the low 8 bits.
namespace import ztcl::board::*
poke 1024 81
poke 0xd020 300
set a 1000
poke [expr {$a + 25}] -1
poke [expr {-10240 + 2}] 7
puts "[peek 1024] [peek 53280] [peek 0x401] [peek [expr {$a + 24}]] [peek 55298]"
poke -15368 5
puts [peek 0xc3f8]
