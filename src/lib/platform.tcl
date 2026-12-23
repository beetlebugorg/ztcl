# The platform package 1.0.19: the names of the system and the CPU, as
# the manual page platform.n of Tcl 8.6 describes them. src/tcllib.zig
# has this file.
#
# An identifier is OS-CPU. The OS part comes from tcl_platform(os) with
# the names of Tcl (macosx, linux, win32), and the CPU part from
# tcl_platform(machine), with ix86 for the 32-bit Intel CPUs.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::platform {
    namespace export generic identify patterns
}

proc ::platform::generic {} {
    global tcl_platform
    set os [expr {[info exists tcl_platform(os)] ? $tcl_platform(os) : "unknown"}]
    set cpu [expr {[info exists tcl_platform(machine)] ? $tcl_platform(machine) : "unknown"}]
    set plat [expr {[info exists tcl_platform(platform)] ? $tcl_platform(platform) : "unix"}]
    # The system comes from tcl_platform(os), as in Tcl: "Windows NT" is
    # win32, or cygwin on a unix platform (platform-5.0).
    set os [string tolower [lindex $os 0]]
    if {$os eq "windows"} {
        set os [expr {$plat eq "unix" ? "cygwin" : "win32"}]
    } else {
        switch -glob -- $os {
            darwin {set os macosx}
            sunos* {set os solaris}
            aix* {set os aix}
            hp-ux* {set os hpux}
            freebsd* {set os freebsd}
            netbsd* {set os netbsd}
            openbsd* {set os openbsd}
        }
    }
    set cpu [string tolower $cpu]
    switch -glob -- $cpu {
        i*86 - x86 - intel {set cpu ix86}
        amd64 - x86_64 {set cpu x86_64}
        aarch64 {set cpu arm64}
        "" {set cpu unknown}
    }
    if {$os eq "macosx" && $cpu eq "arm64"} {set cpu arm}
    regsub -all -- - $cpu _ cpu
    return $os-$cpu
}

# The identifier with the details of the system. On macOS it names the
# version of the system from the major version of Darwin, as Tcl 9.1
# does: Darwin 20 to 24 are macOS 11 to 15, Darwin 25 is macOS 26, and
# Darwin 13 to 19 are macOS 10.9 to 10.15. Elsewhere it is generic.
proc ::platform::identify {} {
    global tcl_platform
    set id [generic]
    lassign [split $id -] os cpu
    if {$os ne "macosx" || ![info exists tcl_platform(osVersion)]} {
        return $id
    }
    set major [lindex [split $tcl_platform(osVersion) .] 0]
    if {![string is integer -strict $major]} {return $id}
    if {$major >= 25} {
        return macos[expr {$major + 1}]-$cpu
    } elseif {$major >= 20} {
        return macos[expr {$major - 9}]-$cpu
    } elseif {$major >= 13} {
        return macosx10.[expr {$major - 4}]-$cpu
    }
    return $id
}

# The identifiers that a package built for an identifier can run on:
# the identifier, its generic form, and tcl for pure Tcl packages. An
# identifier of a version of macOS also has each older version, and on
# arm the x86_64 code of each version, which Rosetta runs.
proc ::platform::patterns {id} {
    if {[regexp {^macos(\d+)-(.+)$} $id -> v cpu]} {
        set out {}
        for {} {$v >= 11} {incr v -1} {
            # No macOS 16 to 25: macOS 26 came after macOS 15.
            if {$v > 15 && $v < 26} continue
            lappend out macos$v-$cpu
            if {$cpu eq "arm"} {lappend out macos$v-x86_64}
        }
        foreach m {15 14 13 12 11 10 9} {lappend out macosx10.$m-x86_64}
        return [lappend out tcl]
    }
    if {[regexp {^macosx10\.(\d+)-(.+)$} $id -> m cpu]} {
        set out {}
        for {} {$m >= 9} {incr m -1} {lappend out macosx10.$m-$cpu}
        return [lappend out tcl]
    }
    set out [list $id]
    set generic [generic]
    if {$generic ni $out && [string match [lindex [split $generic -] 0]* $id]} {
        lappend out $generic
    }
    lappend out tcl
    return $out
}

package provide platform 1.0.19
