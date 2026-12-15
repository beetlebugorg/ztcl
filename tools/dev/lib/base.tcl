# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The base procs that each command of the dev tool shares (docs/dev/dev-tool.md):
#
#   dev::path PART...       a path under the root of the tree
#   dev::read PATH          the text of a file, in UTF-8
#   dev::write PATH TEXT    writes a file, in UTF-8
#   dev::run ?OPTIONS? CMD...
#                           runs a program with a log and a memory cap
#   dev::git ARG...         the output of git, in the root of the tree
#   dev::tmpRoot            the temp folder
#
# dev::run is the only way that a command starts a program. It prints one
# line for the step, keeps the full output in .dev/logs/NAME.log, and
# stops the command on a failure with the last lines of the log.

# A path under the root of the tree.
proc dev::path {args} {
    variable top
    file join $top {*}$args
}

# The text of a file, in UTF-8.
# The bytes of a file.
proc dev::readBinary {path} {
    set f [open $path rb]
    set data [read $f]
    close $f
    return $data
}

proc dev::read {path} {
    set fh [open $path r]
    fconfigure $fh -encoding utf-8
    set text [::read $fh]
    close $fh
    return $text
}

# Writes a file, in UTF-8, with the line ends of the text on each host:
# on Windows a "\n" stays one LF. With -append, adds to the end.
proc dev::write {path text {mode w}} {
    if {$mode eq "-append"} {set mode a}
    set fh [open $path $mode]
    fconfigure $fh -encoding utf-8 -translation lf
    puts -nonewline $fh $text
    close $fh
}

# The temp folder: TMPDIR, else TEMP on Windows, else /tmp. On Windows,
# /tmp is a path on the current drive, and exec runs no program by such
# a path.
proc dev::tmpRoot {} {
    foreach name {TMPDIR TEMP} {
        if {$name eq "TEMP" && $::tcl_platform(platform) ne "windows"} break
        if {[info exists ::env($name)] && $::env($name) ne ""} {return [file normalize $::env($name)]}
    }
    return /tmp
}

# The output of git, run in the root of the tree.
proc dev::git {args} {
    exec git -C [path] {*}$args
}

# 1 when systemd-run can make a user scope here, once for the process. A
# container with no session bus has the program but no scope.
proc dev::canCap {} {
    variable canCap
    if {![info exists canCap]} {
        set canCap [expr {[auto_execok systemd-run] ne "" &&
            ![catch {exec systemd-run --user --scope -q -- true 2>@1}]}]
    }
    return $canCap
}

# Runs a program: dev::run ?-log NAME? ?-mem SIZE? ?-quiet? CMD ARG...
#
# -log NAME   the log is .dev/logs/NAME.log (default: the program name)
# -mem SIZE   the memory cap on Linux, through systemd-run (default 4G)
# -quiet      prints no line for the step
#
# The result is the output of the program. On a failure, the command
# stops with the exit code and the last 20 lines of the log.
proc dev::run {args} {
    set log ""
    set mem 4G
    set quiet 0
    while {[string index [lindex $args 0] 0] eq "-"} {
        set args [lassign $args opt]
        switch -- $opt {
            -log {set args [lassign $args log]}
            -mem {set args [lassign $args mem]}
            -quiet {set quiet 1}
            default {error "dev::run: unknown option $opt"}
        }
    }
    if {$log eq ""} {set log [file rootname [file tail [lindex $args 0]]]}
    file mkdir [path .dev logs]
    set logfile [path .dev logs $log.log]
    set cmd $args
    if {$::tcl_platform(os) eq "Linux" && $mem ne "" && [dev::canCap]} {
        set cmd [list systemd-run --user --scope -q -p MemoryMax=$mem -p MemorySwapMax=0 -- {*}$cmd]
    }
    if {!$quiet} {puts -nonewline "[join $args] ... "; flush stdout}
    set start [clock milliseconds]
    set failed [catch {exec {*}$cmd 2>@1} out]
    dev::write $logfile $out\n
    set secs [format %.1f [expr {([clock milliseconds] - $start) / 1000.0}]]
    if {$failed} {
        if {!$quiet} {puts "failed, ${secs} s (.dev/logs/$log.log)"}
        set tail [join [lrange [split $out \n] end-19 end] \n]
        fail "[lindex $args 0] failed:\n$tail"
    }
    if {!$quiet} {puts "ok, ${secs} s"}
    return $out
}
