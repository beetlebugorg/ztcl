# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A bad plugin: it allocates with no end. The memory limit stops it.
proc run {text} {
    set l {}
    while 1 { lappend l [string repeat $text 1000] }
}
