# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Marks the `tcl` blocks of the docs that a reader can run in the page.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/mark-run.tcl ?-n? ?-v? RUNNER ?FILE ...?
#
# With no FILE, the files are each page below docs/, except docs/dev/.
# The tool goes through the ```tcl blocks of a page in order, as one
# session: the script of a step is the script of the session so far,
# then the block. It runs the script of a step two times with RUNNER,
# in a new empty folder each time, with no capability, no standard
# input, and the compute limit of the live examples of the site
# (docs/site/live.js). The output of a block is the output of its step
# less the output of the session before it. A block with no comment
# line before it passes when these conditions are true:
#
# - Each run exits with 0 and writes nothing to stderr.
# - The two runs write the same output, and the output of the session
#   before the block does not change.
# - The output equals the ```text block after the block, if the page
#   has one there (tools/docs/doc-examples.tcl checks this in CI).
#
# A block that passes gets `<!-- session -->` and joins the session. A
# block that fails gets no mark and stays out of the session. A block
# with no output passes too, so that the blocks after it get its procs.
# At the end of the page, the tool removes the mark of each such block
# that the blocks after it do not need, and of each such block after the
# last block with output.
#
# A block of `<!-- session: SETUP -->` that a person wrote runs the line
# SETUP before the block, in the session and in the page: use it for a
# block that needs one line from outside the page, such as a stub of a
# proc. The tool runs each block of `<!-- session -->` and of
# `<!-- run -->` that is on the page already, as part of the session.
# A `<!-- run -->` block before a new session block becomes a session
# block, so that the page gives its state to the blocks after it. A
# session block that fails is a FAIL line. The tool skips the blocks
# with each other comment line.
#
# A block that needs a capability (files, channels, the clock, the
# network, the event loop) stops with an error, so it gets no mark. A
# block that catches that error gets no mark too: the tool defines
# `unknown` to write to stderr, and it looks for "needs the capability"
# in the output.
#
# The tool prints one line for each block that it marks, then the
# counts. With -n, it changes no file. With -v, it gives the reason for
# each block that it does not mark on stderr.
#
# The site runs a marked block in ztcl.wasm. A block that works in the
# runner and not in ztcl.wasm gets `<!-- run: native -->` by hand.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set LIMIT 50000000

set dry 0
set verbose 0
while {[lindex $argv 0] in {-n -v}} {
    if {[lindex $argv 0] eq "-n"} { set dry 1 } else { set verbose 1 }
    set argv [lrange $argv 1 end]
}
# With -v, a line on stderr for each block with no mark, and the reason.
proc skip {where why} {
    if {$::verbose} { puts stderr "skip $where: $why" }
}
if {![llength $argv]} {
    puts stderr "usage: mark-run.tcl ?-n? ?-v? RUNNER ?FILE ...?"
    exit 2
}
set runner [file normalize [lindex $argv 0]]
set files [lrange $argv 1 end]
if {![llength $files]} {
    proc walk {dir} {
        set out {}
        foreach f [lsort [glob -nocomplain -directory $dir -types f *.md]] { lappend out $f }
        foreach d [lsort [glob -nocomplain -directory $dir -types d *]] {
            if {[file tail $d] eq "dev"} continue
            lappend out {*}[walk $d]
        }
        return $out
    }
    set files [walk [file join $root docs]]
}

proc readfile {path} {
    set h [open $path r]
    fconfigure $h -encoding utf-8 -translation lf
    set t [read $h]
    close $h
    return $t
}
proc writefile {path text} {
    set h [open $path w]
    fconfigure $h -encoding utf-8 -translation lf
    puts -nonewline $h $text
    close $h
}

# The scratch folder of the runs: below zig-out of the checkout.
set work [file join $root zig-out mark-run]
file delete -force $work
file mkdir $work
set serial 0

# A line before each script: a call of a command that does not exist
# writes to stderr, so a block that catches the error of a command of
# a capability, or of another platform, gets no mark.
set probe {proc unknown {args} {puts stderr "no command [lindex $args 0]"; return -code error "invalid command name \"[lindex $args 0]\""}; }

# Runs a script in a new empty folder. Gives {code stdout stderr}.
proc run {script} {
    global runner work serial LIMIT
    set dir [file join $work [incr serial]]
    file mkdir $dir
    set f [file join $dir main.tcl]
    writefile $f $::probe$script
    set err [file join $work err-$serial]
    set here [pwd]
    cd $dir
    set failed [catch {exec -keepnewline -ignorestderr $runner --compute $LIMIT $f < /dev/null 2> $err} out opts]
    cd $here
    set code 0
    if {$failed} {
        set code [lindex [dict get $opts -errorcode] 2]
        if {$code eq ""} { set code 1 }
        # exec adds this line to the output of a child that failed.
        regsub {\n?child process exited abnormally\n?$} $out {} out
    }
    set e [readfile $err]
    file delete -force $dir $err
    return [list $code $out $e]
}

# Runs a step of the session two times. Gives {ok output reason}:
# the output of the block alone, or the reason that it fails.
proc step {script before want} {
    lassign [run $script] c1 o1 e1
    if {$c1 != 0 || $e1 ne ""} {
        # The runner writes the message of an error to stdout, and the
        # trace to stderr.
        set msg [expr {$c1 != 0 ? [lindex [split [string trim $o1] \n] end] : [lindex [split [string trim $e1] \n] 0]}]
        return [list 0 "" "error: $msg"]
    }
    if {[string range $o1 0 [string length $before]-1] ne $before} { return [list 0 "" "the output of the session before it changed"] }
    set mine [string range $o1 [string length $before] end]
    if {[string match "*needs the capability*" $mine]} { return [list 0 "" "it catches the error of a capability"] }
    lassign [run $script] c2 o2 e2
    if {$c2 != 0 || $e2 ne "" || $o2 ne $o1} { return [list 0 "" "a second run differs"] }
    if {$want ne "-none-" && $mine ne $want} { return [list 0 "" "the output differs from the text block"] }
    return [list 1 $mine ""]
}

# The blocks of a page: {start end body want comment} for each ```tcl
# block at column 0. `start` and `end` are the indexes of the fence
# lines, `want` is the text of a ```text block that follows, with one
# empty line between them at most, or -none-, and `comment` is the line
# before the block when it is a comment, or an empty string.
proc blocks {lines} {
    set out {}
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        set l [lindex $lines $i]
        if {![regexp {^(```+|~~~+)(.*)$} $l -> tick info]} continue
        set j [expr {$i + 1}]
        while {$j < $n && [string trimright [lindex $lines $j]] ne $tick} { incr j }
        if {$j >= $n} break
        set prev [expr {$i > 0 ? [string trim [lindex $lines $i-1]] : ""}]
        if {$tick eq "```" && [string trim $info] eq "tcl"} {
            set body [join [lrange $lines $i+1 $j-1] \n]\n
            set want -none-
            set k [expr {$j + 1}]
            if {$k < $n && [lindex $lines $k] eq ""} { incr k }
            if {$k < $n && [lindex $lines $k] eq "```text"} {
                set m [expr {$k + 1}]
                while {$m < $n && [lindex $lines $m] ne "```"} { incr m }
                if {$m < $n} { set want [join [lrange $lines $k+1 $m-1] \n]\n }
                if {$want eq "\n"} { set want "" }
            }
            lappend out [list $i $j $body $want [expr {[string match <!--* $prev] ? $prev : ""}]]
        }
        set i $j
    }
    return $out
}

set total 0
set marked 0
set failed 0
foreach file $files {
    set text [readfile $file]
    set lines [split $text \n]
    set rel [string range $file [string length $root/] end]
    # The session of the page: its script and its output.
    set script ""
    set before ""
    # The new marks: {start word hasOutput} for each block, in order.
    set marks {}
    # The script of each block of the session, in order.
    set pieces {}
    foreach b [blocks $lines] {
        lassign $b start end body want comment
        set where $rel:[expr {$start + 1}]
        set setup ""
        if {$comment eq "<!-- run -->"} {
            # A run block of ztcl::typeset or ztcl::pdf needs files.
            if {[regexp {ztcl::(typeset|pdf)} $body]} continue
            set kind run
        } elseif {$comment eq "<!-- session -->"} {
            set kind old
        } elseif {[regexp {^<!-- session: (.*) -->$} $comment -> setup]} {
            set kind old
            append setup \n
        } elseif {$comment ne ""} {
            continue
        } else {
            set kind new
            incr total
        }
        lassign [step $script$setup$body $before $want] ok mine why
        if {!$ok} {
            if {$kind eq "old"} {
                puts "FAIL $where: $why"
                incr failed
            } elseif {$kind eq "run"} {
                skip $where "a run block that does not join the session: $why"
            } else {
                skip $where $why
            }
            continue
        }
        append script $setup$body
        append before $mine
        lappend pieces $setup$body
        if {$kind eq "new"} {
            lappend marks [list $start session [expr {$mine ne ""}] [expr {[llength $pieces] - 1}]]
        } elseif {$kind eq "run"} {
            lappend marks [list [expr {$start - 1}] run 1 [expr {[llength $pieces] - 1}]]
        }
    }
    # No mark for a block with no output that the blocks after it do not
    # need: the session with no such block gives the same output.
    set out {}
    set gone {}
    foreach m $marks {
        lassign $m at word has piece
        if {$word eq "session" && !$has} {
            set rest {}
            for {set i 0} {$i < [llength $pieces]} {incr i} {
                if {$i != $piece && $i ni $gone} { append rest [lindex $pieces $i] }
            }
            lassign [run $rest] c o e
            if {$c == 0 && $e eq "" && $o eq $before} {
                skip $rel:[expr {$at + 1}] "no output, and the blocks after it do not need it"
                lappend gone $piece
                continue
            }
        }
        lappend out $m
    }
    set marks $out
    # No mark for a block with no output after the last block with output.
    while {[llength $marks] && ![lindex $marks end 2]} {
        skip $rel:[expr {[lindex $marks end 0] + 1}] "no output, and no block with output after it"
        set marks [lrange $marks 0 end-1]
    }
    # A run block before a new session block becomes a session block.
    set new 0
    set edits {}
    foreach m [lreverse $marks] {
        lassign $m at word
        if {$word eq "session"} {
            set new 1
            lappend edits [list insert $at]
            incr marked
            puts "$rel:[expr {$at + 1}]"
        } elseif {$new} {
            lappend edits [list change $at]
        }
    }
    if {$dry || ![llength $edits]} continue
    foreach e $edits {
        lassign $e op at
        if {$op eq "insert"} {
            set lines [linsert $lines $at "<!-- session -->"]
        } else {
            lset lines $at "<!-- session -->"
        }
    }
    writefile $file [join $lines \n]
}
file delete -force $work
puts "$marked of $total blocks marked[expr {$failed ? ", $failed marked blocks fail" : ""}]"
