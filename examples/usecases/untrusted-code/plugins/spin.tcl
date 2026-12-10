# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A bad plugin: it loops with no end. The compute limit stops it.
proc run {text} {
    set i 0
    while 1 { incr i }
}
