# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The differential fuzzer of the commands (ztcl#2433).
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fuzz/api-fuzz.tcl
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
# "differs" line in the record. Calls of the deny list loop for a long time
# or wait in tclsh, and are not made. Each failure prints a line FAIL; the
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

proc apifuzz::hex {s} {binary encode hex [encoding convertto utf-8 $s]}
proc apifuzz::unhex {h} {encoding convertfrom utf-8 [binary decode hex $h]}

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
proc apifuzz::run {prog calls} {
    variable root
    set path [file join $root .zig-cache api-fuzz-[pid].txt]
    file mkdir [file dirname $path]
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    foreach call $calls {
        set line {}
        foreach w $call { lappend line [hex $w] }
        puts $f $line
    }
    close $f
    set script [file join $root tools fuzz api-fuzz.tcl]
    set out {}
    if {[catch {exec {*}$prog $script -worker $path 2>@1} text]} {
        file delete $path
        return -code error "[lindex $prog 0]: [string range $text 0 300]"
    }
    file delete $path
    foreach line [split $text \n] {
        if {[llength $line] != 3} continue
        lassign $line code r ec
        lappend out [list $code [unhex $r] [unhex $ec]]
    }
    if {[llength $out] != [llength $calls]} {
        return -code error "[lindex $prog 0]: [llength $out] results for [llength $calls] calls"
    }
    return $out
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
    set start [clock milliseconds]
    set runner [file join $root zig-out bin ztcl]
    set cmds [commands]
    set calls [fixed $cmds]
    set lines {}
    set bad 0
    set diffcmd {}
    set total 0
    foreach v {8.6 9.1} {
        set prog [list $runner --tcl $v --allow interp,clock --tclsh]
        set mine [run $prog $calls]
        set theirs {}
        if {[dict get $tclsh $v] ne ""} { set theirs [run [list [dict get $tclsh $v]] $calls] }
        foreach call $calls a $mine b $theirs {
            if {$theirs eq ""} {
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
        foreach l $old { dict set oldset $l 1 }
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
    # The random calls, compared with tclsh only.
    set state [expr {$seed & 0xffffffff}]
    set rounds 0
    set random 0
    while {[clock milliseconds] - $start < $seconds * 1000} {
        set batch [random $cmds 500]
        foreach v {8.6 9.1} {
            if {[dict get $tclsh $v] eq ""} continue
            set a [run [list $runner --tcl $v --allow interp,clock --tclsh] $batch]
            set b [run [list [dict get $tclsh $v]] $batch]
            foreach call $batch x $a y $b {
                if {[show $x] eq [show $y]} continue
                if {[dict exists $diffcmd $v [lindex $call 0]]} continue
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
