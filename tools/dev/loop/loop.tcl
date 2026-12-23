# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev loop: a build that stays up, for the loop of edit and test on x86-64
# Linux. A change of one line compiles in about a second, where
# `zig build` compiles all of ztcl again. The tool is that of ztk.
#
#   ./dev loop watch            starts the build in the background
#   ./dev loop run ARG ...      waits for the build of the last edit, then runs
#                          the program with the arguments
#   ./dev loop test ?TEXT ...?  the same with the unit tests whose name has a
#                          TEXT; with no TEXT, all of them in 4 processes
#   ./dev loop wait             waits, and prints the errors of the compile
#   ./dev loop status           the state and the time of the last build
#   ./dev loop stop             stops it
#   ./dev loop clean            stops it and removes its cache (about 2 GB)
#
# `run`, `test`, and `wait` start the build when none runs. It stops by
# itself after 30 minutes with no build and no command ($ZTCL_DEV_IDLE, in
# seconds).
#
# One process, `serve`, holds `zig build dev dev-test --watch` and writes
# what it prints into zig-out/dev/log, and "N ok" or "N failed" into
# zig-out/dev/state after each build. A command must not take a build from
# before the last edit. So it writes a new word into zig-out/dev/ask, which
# is an input of both steps: the build that installs it as zig-out/dev/ask-done
# also has each edit from before it.
#
# Not for a landing, a benchmark, or a release: the program is a Debug
# build. The compile of Zig keeps its own state from build
# to build. When a result looks wrong, run `./dev loop clean`, and `zig build`.

set me [file normalize [info script]]
set root [file dirname [file dirname [file dirname [file dirname $me]]]]
set dir $root/zig-out/dev

proc slurp {f} {
    if {[catch {open $f} fd]} {return ""}
    set text [read $fd]
    close $fd
    return $text
}
proc spit {f text} {
    set fd [open $f.new w]
    puts -nonewline $fd $text
    close $fd
    file rename -force $f.new $f
}

# The process id of the server, or "".
proc server {} {
    set pid [string trim [slurp $::dir/pid]]
    if {$pid eq "" || ![file exists /proc/$pid/cmdline]} {return ""}
    if {[string first $::me [slurp /proc/$pid/cmdline]] < 0} {return ""}
    return $pid
}

proc serve {} {
    global dir root zig last builds idle
    spit $dir/pid [pid]
    set idle [expr {[info exists ::env(ZTCL_DEV_IDLE)] ? $::env(ZTCL_DEV_IDLE) : 1800}]
    set builds 0
    set last [clock seconds]
    set exe [expr {[info exists ::env(ZIG)] ? $::env(ZIG) : "zig"}]
    cd $root
    set zig [open [list | $exe build dev dev-test --watch --debounce 30 --cache-dir $dir/cache < /dev/null 2>@1]]
    fconfigure $zig -blocking 0
    set ::log [open $dir/log w]
    fconfigure $::log -buffering line
    fileevent $zig readable output
    tick
    vwait ::done
    foreach p [pid $zig] {catch {exec kill $p}}
    file delete $dir/pid
}
proc output {} {
    global zig log dir builds last
    while {[gets $zig line] >= 0} {
        # Each build starts a new log, so the log has only the last one.
        if {[info exists ::ended] && $line ne ""} {
            unset ::ended
            seek $log 0
            chan truncate $log 0
        }
        puts $log $line
        if {[regexp {^Build Summary: .*} $line]} {
            incr builds
            set last [clock seconds]
            set ::ok [expr {![string match "*failed*" $line]}]
            after cancel report
            after 40 report
        }
    }
    if {[eof $zig]} {
        puts $log "the build process ended"
        spit $dir/state "0 gone"
        set ::done 1
    }
}
# The tree of the steps comes after the summary, so the state comes last.
proc report {} {
    set ::ended 1
    spit $::dir/state "$::builds [expr {$::ok ? "ok" : "failed"}] $::last"
}
proc tick {} {
    if {[file exists $::dir/ask] && [file mtime $::dir/ask] > $::last} {set ::last [file mtime $::dir/ask]}
    if {[clock seconds] - $::last > $::idle} {set ::done 1}
    after 2000 tick
}

proc start {} {
    global dir me
    if {[server] ne ""} return
    if {$::tcl_platform(os) ne "Linux" || $::tcl_platform(machine) ne "x86_64"} {
        puts stderr "./dev loop is for x86-64 Linux: the incremental compile of Zig has no other target yet"
        exit 2
    }
    file mkdir $dir
    foreach f {state ask-done log} {file delete $dir/$f}
    spit $dir/ask start
    exec [info nameofexecutable] $me serve >& $dir/serve.log < /dev/null &
    puts stderr "the first build takes one to two minutes"
    for {set i 0} {$i < 100 && [server] eq ""} {incr i} {after 50}
}

# Waits for a build with each edit from before now. Gives 1 when it passed.
proc await {} {
    global dir
    start
    set word [pid]-[clock microseconds]
    spit $dir/ask $word
    while 1 {
        set state [slurp $dir/state]
        # A build that failed installs the word too: its step needs no
        # compile. The state of that build comes after the word.
        if {[slurp $dir/ask-done] eq $word} break
        if {[server] eq ""} {puts stderr "the build process ended: $dir/log"; exit 2}
        after 20
    }
    while {[slurp $dir/state] eq $state} {
        if {[server] eq ""} {puts stderr "the build process ended: $dir/log"; exit 2}
        after 20
    }
    if {[lindex [slurp $dir/state] 1] eq "ok"} {return 1}
    foreach line [split [slurp $dir/log] \n] {
        if {[string match "failed command:*" $line]} continue
        if {[string match "Build Summary:*" $line]} break
        puts stderr $line
    }
    return 0
}

proc stop {} {
    set pid [server]
    if {$pid eq ""} {return 0}
    set kids {}
    catch {set kids [exec pgrep -P $pid]}
    catch {exec kill $pid}
    foreach k $kids {catch {exec kill $k}}
    file delete $::dir/pid
    return 1
}

set args [lassign $argv cmd]
switch -- $cmd {
    serve {serve}
    watch {start; puts "the build stays up: ./dev loop wait, run, test"}
    wait {exit [expr {![await]}]}
    run {
        if {![await]} {exit 1}
        if {[catch {exec $dir/ztcl {*}$args <@stdin >@stdout 2>@stderr} msg opt]} {
            set code [dict get $opt -errorcode]
            exit [expr {[lindex $code 0] eq "CHILDSTATUS" ? [lindex $code 2] : 1}]
        }
    }
    test {
        if {![await]} {exit 1}
        cd $root
        set n [expr {[llength $args] ? 1 : 4}]
        set bad 0
        # The runner takes one text and a shard from 0.
        if {[llength $args]} {
            foreach a $args {lappend cmds [list --filter=$a]}
        } else {
            for {set i 0} {$i < $n} {incr i} {lappend cmds [list --shard=$i/$n]}
        }
        foreach c $cmds {lappend runs [open [list | $dir/ztcl-unit {*}$c < /dev/null 2>@1]]}
        foreach r $runs {
            puts -nonewline [read $r]
            if {[catch {close $r}]} {set bad 1}
        }
        exit $bad
    }
    status {
        if {[server] eq ""} {puts "no build runs"; exit 1}
        lassign [slurp $dir/state] n state at
        if {$n eq ""} {puts "the first build runs"} else {puts "build $n: $state, [expr {[clock seconds] - $at}] s ago"}
    }
    stop {puts [expr {[stop] ? "stopped" : "no build runs"}]}
    clean {stop; after 300; file delete -force $dir; puts "removed zig-out/dev"}
    default {
        foreach line [lrange [split [slurp $me] \n] 3 22] {puts [string range $line 2 end]}
        exit [expr {$cmd ni {help --help -h {}} ? 2 : 0}]
    }
}
