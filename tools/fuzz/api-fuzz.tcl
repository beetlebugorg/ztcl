# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The differential fuzzer of the commands (ztcl#2433).
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock,event --tclsh tools/fuzz/api-fuzz.tcl
#       ?-seed N? ?-seconds N? ?-accept? ?-tclsh86 PATH? ?-tclsh91 PATH?
#
# The list of commands and of their subcommands comes from the command
# reference (docs/reference/), the same list as tools/docs/ref-coverage.tcl,
# without the areas that reach the host: files, channels, time, threads,
# the system, and the ztcl modules. A fixed set of argument shapes (no
# argument, too many, an empty string, a bad integer, a large integer, a
# float, a negative index, end-1, a long list, a nested list, a dict, a
# Unicode string, a string with a NUL, a variable that does not exist, and
# an option that does not exist) gives the fixed calls of each command and
# subcommand. The seed gives more calls, each a random mix of the shapes.
#
# The same script is the worker: with -worker FILE it reads one call for
# each line of FILE, runs each one in a fresh safe interp with a command
# limit and a time limit, and prints its return code, its result, and its
# -errorcode. Each word goes as hex of UTF-8, so a NUL and a newline pass.
# The driver runs the worker in the runner of zig-out/bin at the levels 8.6
# and 9.1, and in tclsh 8.6 and tclsh 9.1 when they are on the host.
#
# The fixed calls of the two levels of ztcl are in the record
# tests/api/api-fuzz.tsv: the level, the call, the result of ztcl, and
# "same" or "differs" from the tclsh of that level ("-" with no tclsh).
# Any change of a line is a failure; -accept writes the new file. A random
# call that differs from tclsh is a failure when its command has no
# "differs" line in the record and no line in tests/api/api-fuzz-known.tsv,
# which gives the reason of each known difference. Calls of the deny list
# loop for a long time or wait in tclsh, and are not made. Each failure prints a line FAIL; the
# last line has the counts.

namespace eval apifuzz {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable record [file join $root tests api api-fuzz.tsv]
    # A loop or a wait that the limits of tclsh do not stop, or a command
    # that changes the process.
    variable DENY {while for foreach lmap time timerate vwait after update exit
        coroutine yield yieldto tailcall interp}
    # The areas of the reference with no command that reaches the host.
    variable AREAS {strings lists dicts math variables control procs errors introspection objects}
    # The calls of each command in the worker; their order is the order of
    # the record.
    variable SHAPES
    set SHAPES [list {} x 1x 99999999999999999999 1.5 -1 end-1 \
        [lrepeat 200 a] {{a {b c}} {d {e {f}}}} {a 1 b 2} "hé中\U1F600" \
        "a\0b" ::no_such_var -no_such_option]
}

# ---- The worker -----------------------------------------------------------

# Tcl 9 converts with the profile tcl8, so a lone surrogate passes.
if {[lindex [split [info tclversion] .] 0] >= 9} {
    proc apifuzz::hex {s} {binary encode hex [encoding convertto -profile tcl8 utf-8 $s]}
    proc apifuzz::unhex {h} {encoding convertfrom -profile tcl8 utf-8 [binary decode hex $h]}
} else {
    proc apifuzz::hex {s} {binary encode hex [encoding convertto utf-8 $s]}
    proc apifuzz::unhex {h} {encoding convertfrom utf-8 [binary decode hex $h]}
}

# The gzip text R with the system byte of Linux, 3. The libz of each system
# writes its own byte (19 on macOS, 10 on Windows), and the record is of
# Linux. On Linux the byte stays, so a wrong one still shows there.
proc apifuzz::gzipOfLinux {r os} {
    switch -- $os {
        Darwin       { set byte \x13 }
        "Windows NT" { set byte \n }
        default      { return $r }
    }
    if {[string range $r 0 1] ne "\x1f\x8b" || [string index $r 9] ne $byte} { return $r }
    string replace $r 9 9 \x03
}

proc apifuzz::worker {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    fconfigure stdout -translation lf -encoding utf-8
    while {[gets $f line] >= 0} {
        set call {}
        foreach w $line { lappend call [unhex $w] }
        set i [interp create -safe]
        catch {interp limit $i command -value 20000}
        catch {interp recursionlimit $i 200}
        set code [catch {$i eval $call} r o]
        set ec ""
        if {$code == 1 && [dict exists $o -errorcode]} { set ec [dict get $o -errorcode] }
        catch {interp delete $i}
        if {$code == 0 && [lrange $call 0 1] eq {zlib gzip}} { set r [gzipOfLinux $r $::tcl_platform(os)] }
        # The record has the extension of Linux.
        if {$code == 0 && $call eq {info sharedlibextension} && $r in {.dylib .dll}} { set r .so }
        puts [list $code [hex $r] [hex $ec]]
    }
    close $f
}

# ---- The driver -----------------------------------------------------------

# The names of the commands and the subcommands of each one: a dict.
proc apifuzz::commands {} {
    variable root
    variable AREAS
    variable DENY
    source [file join $root tools docs reference.tcl]
    set out {}
    foreach e [reference::parse] {
        if {[dict get $e area] ni $AREAS} continue
        foreach name [reference::names $e] {
            if {[string match *::* $name] || $name in $DENY} continue
            set subs {}
            foreach s [reference::subcommands $e] {
                if {[string index $s 0] eq "?" || [string index $s 0] eq "-"} continue
                if {[string is alpha -strict $s] && $s ni $subs} { lappend subs $s }
            }
            dict set out $name $subs
        }
    }
    return $out
}

# The fixed calls: each command alone, with each shape, and with too many
# arguments; each subcommand alone, with each shape, and with two shapes.
proc apifuzz::fixed {cmds} {
    variable SHAPES
    set out {}
    dict for {c subs} $cmds {
        foreach s $SHAPES { lappend out [concat [list $c] [expr {$s eq "" ? {} : [list $s]}]] }
        lappend out [list $c a b c d e f g h]
        foreach sub $subs {
            lappend out [list $c $sub]
            set n [llength $SHAPES]
            for {set i 0} {$i < $n} {incr i} {
                lappend out [list $c $sub [lindex $SHAPES $i]]
                lappend out [list $c $sub [lindex $SHAPES $i] [lindex $SHAPES [expr {($i + 1) % $n}]]]
            }
        }
    }
    return $out
}

# A small random generator, the same on each engine: a linear congruence.
proc apifuzz::rand {n} {
    variable state
    set state [expr {($state * 6364136223846793005 + 1442695040888963407) % 18446744073709551616}]
    return [expr {($state >> 33) % $n}]
}

proc apifuzz::random {cmds count} {
    variable SHAPES
    set names [dict keys $cmds]
    set out {}
    for {set k 0} {$k < $count} {incr k} {
        set c [lindex $names [rand [llength $names]]]
        set call [list $c]
        set subs [dict get $cmds $c]
        if {[llength $subs] && [rand 10] < 8} { lappend call [lindex $subs [rand [llength $subs]]] }
        set m [rand 5]
        for {set j 0} {$j < $m} {incr j} {
            switch [rand 4] {
                0 { lappend call [expr {[rand 41] - 20}] }
                1 { lappend call [lrepeat [rand 6] [rand 100]] }
                default { lappend call [lindex $SHAPES [rand [llength $SHAPES]]] }
            }
        }
        lappend out $call
    }
    return $out
}

# Runs the calls in a program, and gives a list of {code result errorcode}.
# Runs a list of jobs {prog calls} at the same time, and gives the results
# of each job: a list of {code result errorcode} for each call. A program
# that crashes on a call gives the result {crash SIGNAL} for that call,
# and a new worker goes on with the next one.
proc apifuzz::runAll {jobs} {
    variable root
    variable jobs_left
    variable job
    file mkdir [file join $root .zig-cache]
    set jobs_left 0
    set k 0
    foreach j $jobs {
        lassign $j prog calls
        set job($k,prog) $prog
        set job($k,calls) $calls
        set job($k,out) {}
        set job($k,text) ""
        start $k
        incr jobs_left
        incr k
    }
    while {$jobs_left > 0} { vwait [namespace current]::jobs_left }
    set res {}
    for {set i 0} {$i < $k} {incr i} {
        if {[info exists job($i,error)]} {
            set e $job($i,error)
            array unset job
            return -code error $e
        }
        lappend res $job($i,out)
    }
    array unset job
    return $res
}

proc apifuzz::start {k} {
    variable root
    variable job
    set path [file join $root .zig-cache api-fuzz-[pid]-$k.txt]
    set job($k,path) $path
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    foreach call [lrange $job($k,calls) [llength $job($k,out)] end] {
        set line {}
        foreach w $call { lappend line [hex $w] }
        puts $f $line
    }
    close $f
    set script [file join $root tools fuzz api-fuzz.tcl]
    set ch [open |[list {*}$job($k,prog) $script -worker $path 2>@1] r]
    fconfigure $ch -blocking 0 -translation lf
    set job($k,text) ""
    fileevent $ch readable [list [namespace current]::collect $k $ch]
}

proc apifuzz::collect {k ch} {
    variable job
    variable jobs_left
    append job($k,text) [read $ch]
    if {![eof $ch]} return
    fconfigure $ch -blocking 1
    set failed [catch {close $ch} msg opts]
    foreach line [split $job($k,text) \n] {
        if {[catch {llength $line} n] || $n != 3 || ![string is integer -strict [lindex $line 0]]} continue
        if {![string is xdigit [lindex $line 1]] || ![string is xdigit [lindex $line 2]]} continue
        lassign $line code r ec
        lappend job($k,out) [list $code [unhex $r] [unhex $ec]]
    }
    file delete $job($k,path)
    set n [llength $job($k,calls)]
    if {$failed} {
        set ec [expr {[dict exists $opts -errorcode] ? [dict get $opts -errorcode] : "NONE"}]
        if {[lindex $ec 0] ne "CHILDKILLED"} {
            set job($k,error) "[lindex $job($k,prog) 0]: $ec: [string range $job($k,text) end-300 end]"
            incr jobs_left -1
            return
        }
        lappend job($k,out) [list crash [lindex $ec 2] {}]
        if {[llength $job($k,out)] < $n} {
            start $k
            return
        }
    }
    if {[llength $job($k,out)] != $n} {
        set job($k,error) "[lindex $job($k,prog) 0]: [llength $job($k,out)] results for $n calls"
    }
    incr jobs_left -1
}

# A result as one line of the record.
proc apifuzz::show {res} {
    lassign $res code r ec
    set text [list $code $r $ec]
    return [string map [list \\ \\\\ \n \\n \t \\t \r \\r \0 \\0] $text]
}

proc apifuzz::main {argv} {
    variable root
    variable record
    variable state
    set seed [clock format [clock seconds] -format %Y%m%d -gmt 1]
    set seconds 60
    set accept 0
    set tclsh {8.6 {} 9.1 {}}
    foreach v {8.6 9.1} {
        set p [auto_execok tclsh$v]
        if {$p ne ""} { dict set tclsh $v $p }
    }
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set o [lindex $argv $i]
        switch -- $o {
            -seed { set seed [lindex $argv [incr i]] }
            -seconds { set seconds [lindex $argv [incr i]] }
            -accept { set accept 1 }
            -tclsh86 { dict set tclsh 8.6 [lindex $argv [incr i]] }
            -tclsh91 { dict set tclsh 9.1 [lindex $argv [incr i]] }
            default { puts stderr "api-fuzz: unknown option $o"; exit 2 }
        }
    }
    if {$accept && ([dict get $tclsh 8.6] eq "" || [dict get $tclsh 9.1] eq "")} {
        puts stderr "api-fuzz: -accept needs tclsh 8.6 and tclsh 9.1"
        exit 2
    }
    set start [clock milliseconds]
    set runner [info nameofexecutable]
    set cmds [commands]
    set calls [fixed $cmds]
    set lines {}
    set bad 0
    set diffcmd {}
    set total 0
    # The two levels of ztcl and each tclsh run at the same time.
    set jobs {}
    foreach v {8.6 9.1} {
        lappend jobs [list [list $runner --tcl $v --allow interp,clock,file,channels --tclsh] $calls]
        if {[dict get $tclsh $v] ne ""} { lappend jobs [list [list [dict get $tclsh $v]] $calls] }
    }
    set results [runAll $jobs]
    set at 0
    foreach v {8.6 9.1} {
        set mine [lindex $results $at]
        incr at
        set theirs {}
        if {[dict get $tclsh $v] ne ""} {
            set theirs [lindex $results $at]
            incr at
        }
        foreach call $calls a $mine b $theirs {
            if {$theirs eq ""} {
                set state -
            } elseif {[lrange $call 0 end] eq {info patchlevel}
                    && [lindex $b 1] ne [dict get {8.6 8.6.16 9.1 9.1.0} $v]} {
                # ztcl gives the patch level of the release that it
                # follows; a tclsh of another patch level is no reference.
                set state -
            } elseif {[show $a] eq [show $b]} {
                set state same
            } else {
                set state differs
                dict set diffcmd $v [lindex $call 0] 1
            }
            lappend lines [join [list $v [show [list $call]] [show $a] $state] \t]
        }
        incr total [llength $calls]
    }
    set text [join $lines \n]\n
    if {$accept} {
        file mkdir [file dirname $record]
        set f [open $record w]
        fconfigure $f -encoding utf-8 -translation lf
        puts -nonewline $f $text
        close $f
        puts "api-fuzz: wrote [llength $lines] lines to tests/api/api-fuzz.tsv"
    } else {
        set old {}
        if {[file exists $record]} {
            set f [open $record r]
            fconfigure $f -encoding utf-8
            set old [split [string trimright [read $f] \n] \n]
            close $f
        }
        set oldset {}
        # With no tclsh of a level, a line of that level has the state -,
        # and it matches the line of the record with the same result of
        # ztcl, whatever the state of tclsh there.
        set oldkey {}
        foreach l $old {
            dict set oldset $l 1
            dict set oldkey [join [lrange [split $l \t] 0 2] \t] $l
        }
        set lines [lmap l $lines {
            set k [join [lrange [split $l \t] 0 2] \t]
            if {[string match *\t- $l] && [dict exists $oldkey $k]} { dict get $oldkey $k } else { set l }
        }]
        set newset {}
        foreach l $lines {
            dict set newset $l 1
            if {![dict exists $oldset $l]} { puts "FAIL new: $l"; incr bad }
        }
        foreach l $old {
            if {![dict exists $newset $l]} { puts "FAIL gone: $l"; incr bad }
        }
        # The commands with a known difference come from the record.
        set diffcmd {}
        foreach l $old {
            lassign [split $l \t] v call - st
            if {$st eq "differs"} {
                set c [lindex [string map [list \\n \n \\t \t \\r \r \\0 \0 \\\\ \\] $call] 0 0]
                dict set diffcmd $v $c 1
            }
        }
    }
    # The commands of tests/api/api-fuzz-known.tsv differ from tclsh for a
    # reason that the file gives, so their random calls are no failure.
    set knownpat {}
    set kf [file join [file dirname $record] api-fuzz-known.tsv]
    if {[file exists $kf]} {
        set f [open $kf]
        foreach l [split [read $f] \n] {
            if {$l eq "" || [string index $l 0] eq "#"} continue
            lassign [split $l \t] v c - pat
            # A fourth field limits the line to the calls that it matches
            # as a regular expression.
            if {$pat ne ""} {
                lappend knownpat $v $c $pat
            } else {
                dict set diffcmd $v $c 1
            }
        }
        close $f
    }
    # The random calls, compared with tclsh only.
    set state [expr {$seed & 0xffffffff}]
    set rounds 0
    set random 0
    while {[clock milliseconds] - $start < $seconds * 1000} {
        set batch [random $cmds 500]
        set jobs {}
        set levels {}
        foreach v {8.6 9.1} {
            if {[dict get $tclsh $v] eq ""} continue
            lappend levels $v
            lappend jobs [list [list $runner --tcl $v --allow interp,clock,file,channels --tclsh] $batch]
            lappend jobs [list [list [dict get $tclsh $v]] $batch]
        }
        set results [runAll $jobs]
        set at 0
        foreach v $levels {
            set a [lindex $results $at]
            set b [lindex $results [expr {$at + 1}]]
            incr at 2
            foreach call $batch x $a y $b {
                if {[show $x] eq [show $y]} continue
                if {[dict exists $diffcmd $v [lindex $call 0]]} continue
                set hit 0
                foreach {kv kc kp} $knownpat {
                    if {$kv eq $v && $kc eq [lindex $call 0] && [regexp -- $kp $call]} { set hit 1; break }
                }
                if {$hit} continue
                puts "FAIL $v [show [list $call]]: ztcl [show $x], tclsh [show $y]"
                incr bad
            }
            incr random [llength $batch]
        }
        incr rounds
        if {[dict get $tclsh 8.6] eq "" && [dict get $tclsh 9.1] eq ""} break
    }
    set ms [expr {[clock milliseconds] - $start}]
    puts "api-fuzz: seed $seed, $total fixed calls, $random random calls, $bad failures, $ms ms"
    exit [expr {$bad > 0}]
}

if {[lindex $argv 0] eq "-worker"} {
    apifuzz::worker [lindex $argv 1]
} else {
    apifuzz::main $argv
}
