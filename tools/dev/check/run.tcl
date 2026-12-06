# SPDX-License-Identifier: BSD-2-Clause
#
# The run of one check, for ./dev check (tools/dev/check.tcl): what the
# machine must have, the time limit, the stop of a process tree, and the
# line of the result.

# ---- The run of a check ------------------------------------------------

# The reason that the machine cannot run a check, or "".
proc dev::check::missing {need ctx} {
    switch -- $need {
        linux {if {$::tcl_platform(os) ne "Linux"} {return "needs Linux"}}
        chrome {if {[dict get $ctx chrome] eq ""} {return "no Chrome: give -chrome PATH or set CHROME"}}
        markdown {if {[shell "[dict get $ctx python] -c 'import markdown_it'"]} {return "no markdown_it in [dict get $ctx python]"}}
        perf {
            # jit-perf counts the user instructions with perf of Linux.
            if {[shell "perf stat -x, -e instructions:u true 2>&1 | grep -q '^\[0-9\]'"]} {
                return "no counter of instructions: no perf, or no instructions:u here"
            }
        }
        default {if {[auto_execok $need] eq ""} {return "no $need on the PATH"}}
    }
    return ""
}

# Runs a shell command with its output to `log`; 1 on a failure.
proc dev::check::shell {command {log /dev/null}} {
    catch {exec sh -c $command > $log 2>@1}
}

# The browser: -chrome, $CHROME, or the first Chrome or Chromium on the PATH.
proc dev::check::chromePath {given} {
    if {$given ne ""} {return $given}
    if {[info exists ::env(CHROME)] && $::env(CHROME) ne ""} {return $::env(CHROME)}
    foreach b {google-chrome chromium chromium-browser} {
        if {[set p [auto_execok $b]] ne ""} {return [lindex $p 0]}
    }
    return ""
}

# The process `pid` and each process under it, parents first.
proc dev::check::tree {pid} {
    set all [list $pid]
    if {![catch {exec pgrep -P $pid} kids]} {
        foreach k [split $kids \n] {lappend all {*}[tree $k]}
    }
    return $all
}

# Runs a command in the background with a time limit in seconds, and
# stops its whole tree at the limit: TERM, then KILL after 5 s. The shell
# around the command writes the exit status to a file when it ends.
# Gives ok, fail, or timeout.
proc dev::check::timed {command log limit} {
    set status $log.status
    file delete $status $status.tmp
    set top [exec sh -c {sh -c "$1" > "$2" 2>&1; echo $? > "$3.tmp"; mv "$3.tmp" "$3"} \
        check $command $log $status &]
    set end [expr {[clock milliseconds] + 1000 * $limit}]
    while {![file exists $status]} {
        if {[clock milliseconds] >= $end} {
            set all [tree $top]
            foreach p $all {catch {exec kill -TERM $p}}
            after 5000
            foreach p $all {catch {exec kill -KILL $p}}
            file delete $status $status.tmp
            return timeout
        }
        after 500
    }
    set code [string trim [dev::read $status]]
    file delete $status
    expr {$code eq "0" ? "ok" : "fail"}
}

# The folders of the user in the temp folder, except the ones that stay
# by design: the sockets of `ztcl observe`, and the folders of Chromium
# and of the compile cache of Node, which no setting moves.
proc dev::check::tmpDirs {} {
    set root [expr {[info exists ::env(TMPDIR)] && $::env(TMPDIR) ne "" ? $::env(TMPDIR) : "/tmp"}]
    set out [dict create]
    foreach d [glob -nocomplain -types d -directory $root *] {
        set t [file tail $d]
        if {[regexp {^ztcl-[0-9]+$} $t] || [string match org.chromium.Chromium.* $t] || $t eq "node-compile-cache"} continue
        if {![catch {file attributes $d -owner} owner] && $owner eq $::tcl_platform(user)} {
            dict set out $d 1
        }
    }
    return $out
}

# The last line of a log that is not empty, cut to 70 characters.
proc dev::check::lastLine {path} {
    set last ""
    catch {
        foreach line [split [dev::read $path] \n] {
            if {[string trim $line] ne ""} {set last [string trim $line]}
        }
    }
    string range $last 0 69
}

# Runs one check, prints its line, and gives ok, fail, or skip.
proc dev::check::runOne {name ctx results} {
    variable checks
    set c [dict get $checks $name]
    set why ""
    foreach u [dict get $c uses] {
        if {[dict exists $results $u] && [dict get $results $u] eq "skip"} {
            set why "uses the output of $u, which was skipped"
        }
    }
    foreach n [dict get $c needs] {
        if {$why eq ""} {set why [missing $n $ctx]}
    }
    if {$why ne ""} {
        dev::events::emit end $name [list skip 0 $why]
        return skip
    }
    set logs [dict get $ctx logs]
    set command [string map [list %L $logs %P [dict get $ctx python] %C [dict get $ctx cap] \
        %B [dict get $ctx chrome] %Z {zig-out/bin/ztcl --allow file,channels,exec --tclsh}] [dict get $c command]]
    set log [file join $logs $name.log]
    dev::events::emit start $name $log
    set start [clock seconds]
    set state [timed $command $log [dict get $c limit]]
    set secs [expr {[clock seconds] - $start}]
    switch -- $state {
        ok {dev::events::emit end $name [list ok $secs]}
        timeout {dev::events::emit end $name [list fail $secs "timeout after [dict get $c limit] s"]}
        fail {dev::events::emit end $name [list fail $secs [lastLine $log]]}
    }
    expr {$state eq "ok" ? "ok" : "fail"}
}
