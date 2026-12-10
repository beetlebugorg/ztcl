# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A picture of a page in a browser test, for the dev panel
# (docs/dev/dev-tool.md). When DEV_SHOTS names a folder, devShot writes a
# PNG of the page there and prints the record `##dev shot PATH TITLE`,
# which a run of ./dev check reads. With no DEV_SHOTS, it does nothing.
# A tool loads it with `source [file join [file dirname [info script]] dev shot.tcl]`
# and gives a page of ztcl::cdp.

proc devShot {page title} {
    if {![info exists ::env(DEV_SHOTS)] || $::env(DEV_SHOTS) eq ""} return
    set file [file join $::env(DEV_SHOTS) [regsub -all {[^A-Za-z0-9._-]+} $title -].png]
    ztcl::cdp screenshot $page $file
    puts "##dev shot $file {[string map [list \{ "" \} "" \\ ""] $title]}"
}
