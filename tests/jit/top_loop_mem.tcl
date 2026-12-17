# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a loop at the top level that runs into the memory
# limit stops at the same pass with the JIT and with no JIT (#629).
# jit-diff-flags: --mem 8000000
set s ""
set n 0
set r [catch { while 1 { append s xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; incr n } } msg]
puts "$r [expr {$n > 1000}]"
puts $msg
