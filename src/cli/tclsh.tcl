# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The script file or the commands of stdin of the `ztcl` program as
# tclsh (runTclsh of src/cli/main.zig), as the tclsh manual and
# main.test of Tcl give them. The program appends the two arguments:
# the script file, or an empty string for stdin, and its encoding.
#
# With a script file, an error prints the trace of the error, without
# the frames of this script, and the exit code is 1. From stdin, the
# loop evaluates each complete command at the global level. When
# tcl_interactive is true, it prints the result of each command and
# then the prompt: the script of tcl_prompt1, or "% ". A line that
# leaves the command incomplete runs the script of tcl_prompt2. A
# closed stdout or stderr drops the output, and a closed stdin ends
# the loop.
apply {{file enc} {
    # The trace of an error up to the last frame that starts with TAIL.
    set trim {{info tail} {
        set i [string last $tail $info]
        if {$i >= 0} {set info [string range $info 0 $i-1]}
        return $info
    }}
    set uplevelTail "\n    (\"uplevel\" body line "
    if {$file ne ""} {
        set call [list source]
        if {$enc ne ""} {lappend call -encoding $enc}
        lappend call $file
        set ::tcl::tclshSource $file
        if {[catch {uplevel #0 $call} msg opts] == 1} {
            set info [apply $trim [dict get $opts -errorinfo] $uplevelTail]
            set info [apply $trim $info "\n    invoked from within\n\"source "]
            set ::errorInfo $info
            if {"stderr" in [chan names]} {catch {puts stderr $info}}
            exit 1
        }
        return
    }
    # From stdin, tcl_interactive holds a boolean (Tcl_Main-5.1): a write
    # of another value fails, and the variable keeps its value. A script
    # file can set any value (Tcl_Main-3.9).
    set ::tcl::tclshInteractive $::tcl_interactive
    trace add variable ::tcl_interactive write [list apply {{args} {
        if {[string is boolean -strict $::tcl_interactive]} {
            set ::tcl::tclshInteractive $::tcl_interactive
            return
        }
        set ::tcl_interactive $::tcl::tclshInteractive
        error "variable must have boolean value"
    }}]
    # Writes TEXT to a standard channel that is open.
    set put {{chan text} {
        if {$chan in [chan names]} {catch {puts -nonewline $chan $text; flush $chan}}
    }}
    set interactive {{} {
        expr {[info exists ::tcl_interactive] && [string is true -strict $::tcl_interactive]}
    }}
    # The prompt N: an error of its script prints the message, and then
    # the prompt "% " for prompt 1 (Tcl_Main-9.2).
    set prompt {{n} {
        upvar 1 put put trim trim uplevelTail uplevelTail
        set var ::tcl_prompt$n
        if {![info exists $var]} {
            if {$n == 1} {apply $put stdout "% "}
            return
        }
        if {[catch {uplevel #0 [set $var]} msg opts] == 1} {
            apply $put stderr $msg\n
            if {$n == 1} {apply $put stdout "% "}
            set info [apply $trim [dict get $opts -errorinfo] $uplevelTail]
            set ::errorInfo "$info\n    (script that generates prompt)"
        }
        apply $put stdout ""
    }}
    set cmd {}
    while {"stdin" in [chan names]} {
        # A script can make stdin nonblocking (Tcl_Main-5.2): the loop
        # waits for each line.
        if {[catch {
            set blocking [chan configure stdin -blocking]
            if {!$blocking} {chan configure stdin -blocking 1}
            set n [gets stdin line]
            if {!$blocking} {chan configure stdin -blocking 0}
        }] || $n < 0} break
        append cmd $line \n
        if {![info complete $cmd]} {
            if {[apply $interactive]} {apply $prompt 2}
            continue
        }
        set now $cmd
        set cmd {}
        set code [catch {uplevel #0 $now} msg opts]
        # A return at level 0 ends with its -code, and a return of more
        # levels is code 2, as in Tcl_RecordAndEvalObj.
        if {$code == 2} {
            set code [expr {[dict get $opts -level] > 1 ? 2 : [dict get $opts -code]}]
        }
        if {$code >= 2} {
            # Level 0 makes an error of it, as Tcl_EvalObjEx does.
            if {$code == 3 || $code == 4} {
                set msg "invoked \"[lindex {{} {} {} break continue} $code]\" outside of a loop"
            } else {
                set msg "command returned bad code: $code"
            }
            set ::errorInfo "$msg\n    while executing\n\"[string trimright $now \n]\""
            apply $put stderr $msg\n
        } elseif {$code == 1} {
            if {[dict exists $opts -errorinfo]} {
                set ::errorInfo [apply $trim [dict get $opts -errorinfo] $uplevelTail]
            } else {
                set ::errorInfo $msg
            }
            apply $put stderr $msg\n
        } elseif {$code == 0 && $msg ne "" && [apply $interactive]} {
            apply $put stdout $msg\n
        }
        if {"stdin" ni [chan names]} break
        if {[apply $interactive]} {apply $prompt 1}
    }
    if {$cmd ne {}} {catch {uplevel #0 $cmd}}
}}
