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
# One process, `serve`, holds `zig build dev dev-test --watch`. A command
# asks it with a file in zig-out/dev/want/ and gets the answer in got/. It
# must not take a program from before the last edit, so the server writes
# a new number into zig-out/dev/ask, an input of the build:
#
#   ask -> a copy, ask-seen -> the two compiles -> their installs -> ask-done
#
# A compile starts after the copy, so it reads each edit from before the
# number, and ask-done has the number only when both programs are in place.
# A build that fails gives no ask-done, and its summary comes after ask-seen.
# When one of the two compilers ended, build.zig changed, a file of src/ is
# gone, or a generated file has a new path, the server starts the build again.
#
# Not for a landing, a benchmark, or a release: the program is a Debug
# build. The compile of Zig keeps its own state from build
# to build. When a result looks wrong, run `./dev loop clean`, and `zig build`.

set me [file normalize [info script]]
set root [file dirname [file dirname [file dirname [file dirname $me]]]]
set dir $root/zig-out/dev
set name "./dev loop"
set idle_name ZTCL_DEV_IDLE
set folders {docs/reference wit}

proc slurp {f} {
    if {[catch {open $f} fd]} {return ""}
    set text [read $fd]
    close $fd
    return $text
}
proc spit {f text} {
    set fd [open $f.[pid] w]
    puts -nonewline $fd $text
    close $fd
    file rename -force $f.[pid] $f
}

# The process id of the server, or "".
proc server {} {
    set pid [string trim [slurp $::dir/pid]]
    if {$pid eq "" || ![file exists /proc/$pid/cmdline]} {return ""}
    if {[string first $::me [slurp /proc/$pid/cmdline]] < 0} {return ""}
    return $pid
}

# The process PID and each process below it.
proc tree {pid} {
    set out $pid
    if {![catch {exec pgrep -P $pid} kids]} {
        foreach k $kids {lappend out {*}[tree $k]}
    }
    return $out
}
proc endTree {pids} {
    set all {}
    foreach p $pids {lappend all {*}[tree $p]}
    foreach p $all {catch {exec kill $p}}
}

# The two compilers that stay up.
proc compilers {} {
    set out {}
    foreach p [pid $::zig] {
        foreach k [tree $p] {
            if {[string first "\0-fincremental\0" [slurp /proc/$k/cmdline]] >= 0} {lappend out $k}
        }
    }
    return [lsort -unique $out]
}

# What the watch of Zig does not see: build.zig, and a new file in a
# folder that a generator reads.
proc shape {} {
    set out {}
    foreach f {build.zig build.zig.zon} {lappend out [file mtime $f] [file size $f]}
    foreach d $::folders {lappend out [lsort [exec find $d -type f]]}
    return $out
}

# The source files. The compiler that stays up keeps the tests of a file that
# is gone, so the build starts again for one. It sees a new file itself.
proc sources {} {return [exec find $::root/src -name *.zig -type f]}
proc gone {} {
    set now [dict create]
    foreach f [sources] {dict set now $f 1}
    foreach f $::sources {if {![dict exists $now $f]} {return $f}}
    set ::sources [dict keys $now]
    return ""
}

# A generated file that the compilers `pids` do not have, or "". Such a file
# is in a folder of the cache with a hash of its inputs, and a compiler that
# stays up reads the path that it got at its start. The build copies each one
# into zig-out/dev/gen/NAME/. Two modules can have files of one name, which a
# compiler calls NAME, NAME0, NAME1, so its file must equal one of the copies.
proc stale {pids} {
    foreach d [glob -nocomplain -type d $::dir/gen/*] {
        set name [file tail $d]
        set copies [lmap f [glob -nocomplain $d/*] {bytes $f}]
        foreach p $pids {
            foreach arg [split [slurp /proc/$p/cmdline] \0] {
                set at [string first = $arg]
                if {![string match -M$name* $arg]} continue
                if {![regexp {^[0-9]*$} [string range $arg [string length -M$name] $at-1]]} continue
                set has [string range $arg $at+1 end]
                if {[file pathtype $has] ne "absolute"} {set has $::root/$has}
                if {[bytes $has] ni $copies} {return $name}
            }
        }
    }
    return ""
}
proc bytes {f} {
    if {[catch {open $f rb} fd]} {return ""}
    set data [read $fd]
    close $fd
    return $data
}

proc serve {} {
    global dir root last idle number batch known starts builds
    cd $root
    set idle [expr {[info exists ::env($::idle_name)] ? $::env($::idle_name) : 1800}]
    set last [clock seconds]
    set number [clock seconds]
    set builds 0
    set batch {}
    set known {}
    set starts 0
    ask
    build
    spit $dir/pid [pid]
    tick
    vwait ::done
    foreach f [glob -nocomplain $dir/want/*] {answer [file tail $f] gone "the build process ended"}
    endTree [pid $::zig]
    file delete $dir/pid
}
# Takes the programs of the compilers before away: each start makes new
# ones, about 750 MB. The other files of the cache stay.
proc sweep {} {
    foreach name {ztcl ztcl-unit} {
        foreach f [glob -nocomplain $::dir/cache/o/*/$name] {file delete -force [file dirname $f]}
    }
}
# Starts the build that stays up.
proc build {} {
    global dir zig
    sweep
    set ::shape [shape]
    set ::sources [sources]
    set ::failed 0
    set exe [expr {[info exists ::env(ZIG)] ? $::env(ZIG) : "zig"}]
    set zig [open [list | $exe build dev dev-test --watch --debounce 30 --cache-dir $dir/cache < /dev/null 2>@1]]
    fconfigure $zig -blocking 0
    set ::log {}
    fileevent $zig readable output
}
proc again {why} {
    global zig known
    puts "[clock format [clock seconds] -format %T] start again: $why"
    flush stdout
    set known {}
    fileevent $zig readable {}
    endTree [pid $zig]
    fconfigure $zig -blocking 1
    catch {close $zig}
    ask
    build
}
# Writes the next number for the build to copy. Any number from FIRST on
# has the edits of the commands that wait.
proc ask {} {
    unset -nocomplain ::seen
    askMore
    set ::first $::number
}
proc askMore {} {
    spit $::dir/ask [incr ::number]
    set ::asked [clock milliseconds]
}
proc has {f} {
    set n [slurp $::dir/$f]
    return [expr {[string is digit -strict $n] && $n >= $::first}]
}
proc output {} {
    global zig log builds last failed
    while {[gets $zig line] >= 0} {
        # The lines of one build end with the tree of its steps.
        if {[info exists ::ended] && $line ne ""} {unset ::ended; set log {}}
        lappend log $line
        if {[regexp {^Build Summary: } $line]} {
            incr builds
            set last [clock seconds]
            set failed [expr {[string match "*failed*" $line] ? [clock milliseconds] : 0}]
            spit $::dir/state "$builds [expr {$failed ? "failed" : "ok"}] $last"
            after cancel {set ::ended 1}
            after 40 {set ::ended 1}
        }
    }
    if {[eof $zig]} {
        puts [join $log \n]
        fileevent $zig readable {}
        set ::done 1
    }
}
proc answer {word how {text ""}} {
    spit $::dir/got/$word "$how\n$text"
    file delete $::dir/want/$word
}
proc reply {how {text ""}} {
    foreach w $::batch {answer $w $how $text}
    set ::batch {}
    set ::starts 0
    set ::last [clock seconds]
}
proc tick {} {
    after 20 tick
    global dir batch last known starts seen failed asked
    set now [clock milliseconds]
    if {[clock seconds] - $last > $::idle && ![llength $batch]} {set ::done 1; return}
    if {![llength $batch]} {
        foreach f [glob -nocomplain $dir/want/*] {lappend batch [file tail $f]}
        # Half of a word has another name: the name of `spit`.
        set batch [lsearch -all -inline -not $batch *.*]
        if {![llength $batch]} return
        if {[shape] ne $::shape} {
            again "build.zig or the list of the files changed"
        } elseif {[set f [gone]] ne ""} {
            again "$f is gone"
        } else {ask}
        return
    }
    if {![info exists seen] && [has ask-seen]} {set seen $now}
    if {[has ask-done]} {
        set ok 1
    } elseif {[info exists seen] && $failed > $seen + 100 && $now > $failed + 60} {
        set ok 0
    } elseif {[info exists seen] && $failed >= $seen - 100 && $now > $asked + 500} {
        # The summary came so soon that it may be of the build before. The
        # next one is not.
        askMore
        return
    } else {
        # A word that comes while the first build starts can be lost.
        if {![info exists seen] && $now > $asked + 10000} {askMore}
        return
    }
    # A compiler that ends while it works can leave the old program, and
    # the build still says that all steps are done.
    set pids [compilers]
    if {[llength $pids] < 2 || ($known ne "" && $pids ne $known)} {
        if {[incr starts] > 2} {
            reply failed "the compiler of Zig ends each time: use zig build\n[join $::log \n]"
        } else {
            again "a compiler ended ($known, now $pids)"
        }
        return
    }
    set known $pids
    if {[set f [stale $pids]] ne "" && $starts < 2} {
        incr starts
        again "a new $f"
        return
    }
    if {$ok} {reply ok} else {reply failed [join $::log \n]}
}

proc start {} {
    global dir me
    if {[server] ne ""} return
    if {$::tcl_platform(os) ne "Linux" || $::tcl_platform(machine) ne "x86_64"} {
        puts stderr "$::name is for x86-64 Linux: the incremental compile of Zig has no other target yet"
        exit 2
    }
    file mkdir $dir
    # Of two commands at the same time, one starts the server.
    if {[file exists $dir/starting] && [clock seconds] - [file mtime $dir/starting] > 15} {file delete $dir/starting}
    if {![catch {open $dir/starting {WRONLY CREAT EXCL}} fd]} {
        close $fd
        if {[server] eq ""} {
            file delete -force {*}[lmap f {want got state ask-seen ask-done pid gen} {string cat $dir/ $f}]
            file mkdir $dir/want $dir/got
            exec [info nameofexecutable] $me serve >& $dir/log < /dev/null &
            puts stderr "the first build takes one to two minutes"
        }
        for {set i 0} {$i < 200 && [server] eq ""} {incr i} {after 50}
        file delete $dir/starting
    } else {
        for {set i 0} {$i < 200 && [server] eq ""} {incr i} {after 50}
    }
    if {[server] eq ""} {puts stderr "the build did not start: $dir/log"; exit 2}
}

# The free space of the disk of the build in MB. A build on a full disk can
# stop with no word.
proc room {} {
    if {[catch {lindex [split [exec df -Pm $::dir] \n] end 3} mb] || ![string is integer -strict $mb]} {return 1000}
    return $mb
}

# Waits for a build with each edit from before now. Gives 1 when it passed.
proc await {} {
    global dir
    start
    set word [pid]-[clock microseconds]
    spit $dir/want/$word ""
    while {![file exists $dir/got/$word]} {
        if {[server] eq ""} {
            after 200
            if {[file exists $dir/got/$word]} break
            puts stderr "the build process ended: $dir/log"
            exit 2
        }
        if {[incr turns] % 100 == 0 && [room] < 100} {
            file delete $dir/want/$word
            puts stderr "the disk is full: [room] MB are free. $::name clean removes the state of the build"
            exit 2
        }
        after 20
    }
    set lines [split [slurp $dir/got/$word] \n]
    file delete $dir/got/$word
    set lines [lassign $lines how]
    if {$how eq "ok"} {return 1}
    foreach line $lines {
        if {[string match "failed command:*" $line]} continue
        if {[string match "Build Summary:*" $line]} break
        puts stderr $line
    }
    if {$how eq "gone"} {exit 2}
    return 0
}

proc stop {} {
    set pid [server]
    if {$pid eq ""} {return 0}
    endTree $pid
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
        # No call stack for each allocation: see keepsStacks in the runner.
        if {![info exists env(ZTCL_TEST_STACKS)]} {set env(ZTCL_TEST_STACKS) 0}
        # The runner takes one text and a shard from 0.
        if {[llength $args]} {
            foreach a $args {lappend cmds [list --filter=$a]}
        } else {
            for {set i 0} {$i < $n} {incr i} {lappend cmds [list --shard=$i/$n]}
        }
        foreach c $cmds {lappend runs [open [list | $dir/ztcl-unit {*}$c < /dev/null 2>@1]]}
        foreach r $runs {
            puts -nonewline [read $r]
            if {[catch {close $r} msg opt]} {
                set bad 1
                # A program that the system stopped has no line with its result.
                set code [dict get $opt -errorcode]
                if {[lindex $code 0] eq "CHILDKILLED"} {puts "stopped by [lindex $code 2] before its end: [lindex $code 3]"}
            }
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
