# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the tools that start programs. Load it with `source`.
# It runs in ztcl and in tclsh 8.6. It needs the capabilities file,
# channels, and exec, and env for `run::tmpdir`.

namespace eval run {
    variable count 0
}

# The exit status of a failed `exec`: the status of the child, 128 + the
# signal number for a child that a signal killed, and 127 for a program
# that did not start.
proc run::status {opts} {
    set ec [dict get $opts -errorcode]
    switch -- [lindex $ec 0] {
        CHILDSTATUS {return [lindex $ec 2]}
        CHILDKILLED {return 139}
        default {return 127}
    }
}

# Runs a program, and gives a list of the exit status and the output with
# the standard error mixed in, as the shell `$(cmd 2>&1)` does. The output
# has no trailing newline. Options before the program: -in TEXT.
proc run::capture {args} {
    set in {}
    while {[string match -* [lindex $args 0]] && [lindex $args 0] eq "-in"} {
        set args [lassign $args - in]
    }
    set cmd [list ::exec {*}$args]
    if {$in ne ""} {lappend cmd << $in}
    lappend cmd 2>@1
    if {[catch $cmd out opts]} {
        set rc [run::status $opts]
        # exec adds a line for an exit status that is not 0.
        regsub {\n?(child process exited abnormally|child killed: [^\n]*)$} $out "" out
        if {$rc == 127} {set out [dict get $opts -errorinfo]}
        return [list $rc [string trimright $out \n]]
    }
    return [list 0 [string trimright $out \n]]
}

# Runs a program with the standard output and error of this script, and
# gives its exit status.
proc run::inherit {args} {
    if {[catch {::exec {*}$args >@stdout 2>@stderr} - opts]} {
        return [run::status $opts]
    }
    return 0
}

# The temp folder: TMPDIR, else TEMP on Windows, else /tmp. On Windows,
# /tmp is a path on the current drive, and exec runs no program by such
# a path.
proc run::tmpbase {} {
    foreach name {TMPDIR TEMP} {
        if {$name eq "TEMP" && $::tcl_platform(platform) ne "windows"} break
        if {[info exists ::env($name)] && $::env($name) ne ""} {return [file normalize $::env($name)]}
    }
    return /tmp
}

# Makes a new folder under run::tmpbase and gives its path.
proc run::tmpdir {prefix} {
    variable count
    set base [run::tmpbase]
    set dir [file join $base $prefix.[pid].[incr count]]
    file mkdir $dir
    return $dir
}

# The text of a file.
proc run::read {path} {
    set f [open $path rb]
    set text [::read $f]
    close $f
    return $text
}

# The last N lines of a text.
proc run::tail {text n} {
    set lines [::split $text \n]
    join [lrange $lines end-[expr {$n - 1}] end] \n
}

# The words of a string, split at white space (as an unquoted shell
# variable splits).
proc run::words {s} {
    regexp -all -inline {\S+} $s
}

# Runs a program and gives a list of its exit status and its output. The
# output has no trailing newline. Options before the program: -in TEXT
# (standard input), -err merge|drop|only (the default is merge: the
# standard error goes into the output; only gives the standard error and
# drops the standard output), -timeout SECONDS (runs `timeout`). The
# dropped output goes to a temp file, because Windows has no /dev/null.
proc run::go {args} {
    set in {}
    set err merge
    set limit {}
    while {[string match -* [lindex $args 0]]} {
        set args [lassign $args o v]
        switch -- $o {
            -in {set in $v}
            -err {set err $v}
            -timeout {set limit [run::timeout $v]}
            default {error "run::go: unknown option $o"}
        }
    }
    set cmd [list ::exec {*}$limit {*}$args]
    if {$in ne ""} {lappend cmd << $in}
    set tmp ""
    switch -- $err {
        merge {lappend cmd 2>@1}
        drop {
            set tmp [run::tmpdir runerr]
            lappend cmd 2> $tmp/err
        }
        only {
            set tmp [run::tmpdir runerr]
            lappend cmd > $tmp/out 2> $tmp/err
        }
    }
    set rc 0
    if {[catch $cmd out opts]} {
        set rc [run::status $opts]
        regsub {\n?(child process exited abnormally|child killed: [^\n]*)$} $out "" out
    }
    if {$err eq "only"} {set out [run::read $tmp/err]}
    if {$tmp ne ""} {file delete -force $tmp}
    return [list $rc [string trimright $out \n]]
}

# The words that run a program with a limit of SECONDS: `timeout` of
# GNU coreutils, or `gtimeout` of Homebrew on macOS. macOS has neither by
# default; then the program runs with no limit.
proc run::timeout {seconds} {
    variable timeoutProg
    if {![info exists timeoutProg]} {
        set timeoutProg {}
        foreach p {timeout gtimeout} {
            if {[auto_execok $p] ne ""} {set timeoutProg $p; break}
        }
    }
    if {$timeoutProg eq ""} {return {}}
    return [list $timeoutProg $seconds]
}

# Runs a program with the standard output and the standard error in two
# files, and gives a dict: code, out, and err (the bytes of each). A
# program that runs longer than SECONDS (the default is 120) gives the
# code 124. Options before the program: -cwd DIR, -timeout SECONDS.
proc run::split {args} {
    variable splitDir
    set cwd {}
    set limit 120
    while {[string match -* [lindex $args 0]]} {
        set args [lassign $args o v]
        switch -- $o {
            -cwd {set cwd $v}
            -timeout {set limit $v}
            default {error "run::split: unknown option $o"}
        }
    }
    if {![info exists splitDir]} {
        set splitDir [run::tmpdir runsplit]
    }
    set old [pwd]
    if {$cwd ne ""} {cd $cwd}
    set code 0
    if {[catch {::exec {*}[run::timeout $limit] {*}$args > $splitDir/out 2> $splitDir/err} - opts]} {
        set code [run::status $opts]
    }
    cd $old
    dict create code $code out [run::readBinary $splitDir/out] err [run::readBinary $splitDir/err]
}

proc run::readBinary {path} {
    set f [open $path rb]
    set data [::read $f]
    close $f
    return $data
}

# Removes the folder of run::split.
proc run::cleanup {} {
    variable splitDir
    if {[info exists splitDir]} {file delete -force $splitDir; unset splitDir}
}
