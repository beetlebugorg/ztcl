# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A bad plugin: it tries to read files outside its folder. The host gives
# it file and channels, so it can read the files of its own folder.
proc run {text} {
    set out {}
    foreach path {notes.txt /etc/passwd ../secret.txt escape.txt ../../../../etc/shadow} {
        if {[catch {set f [open $path]; set data [read $f]; close $f} err]} {
            lappend out "$path: $err"
        } else {
            lappend out "$path: READ [string length $data] bytes"
        }
    }
    if {[catch {lsort [glob -nocomplain *]} seen]} {
        lappend out "glob: $seen"
    } else {
        lappend out "files it can see: $seen"
    }
    return [join $out \n]
}
