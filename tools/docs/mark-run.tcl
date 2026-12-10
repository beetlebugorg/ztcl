# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Marks the `tcl` blocks of the docs that a reader can run in the page.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/mark-run.tcl ?-n? ?-v? RUNNER ?FILE ...?
#
# The tool looks at each ```tcl block of the Markdown files that has no
# comment line `<!-- ... -->` before it. With no FILE, the files are each
# page below docs/, except docs/dev/. The tool runs each block two times
# with RUNNER, in a new empty folder each time, with no capability, no
# standard input, and the compute limit of the live examples of the site
# (docs/site/live.js). It puts a line `<!-- run -->` before a block when
# these conditions are true:
#
# - Each run exits with 0 and writes nothing to stderr.
# - The two runs write the same output, and the output is not empty.
# - The output equals the ```text block after the block, if the page
#   has one there (tools/docs/doc-examples.tcl checks this in CI).
#
# A block that needs a capability (files, channels, the clock, the
# network, the event loop) stops with an error, so it gets no mark. A
# block that catches that error gets no mark too: the tool defines
# `unknown` to write to stderr, and it looks for "needs the capability"
# in the output. The
# tool prints one line for each marked block, then the counts. With -n,
# it changes no file. With -v, it gives the reason for each block that it
# does not mark on stderr.
#
# The site runs a marked block in ztcl.wasm. A block that works in the
# runner and not in ztcl.wasm gets `<!-- run: native -->` by hand: the
# tool skips each block with a comment line before it.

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

# A line before each block: a call of a command that does not exist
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

# The blocks of a page: {start end body want} for each ```tcl block at
# column 0 with no comment line before it. `start` and `end` are the
# indexes of the fence lines, and `want` is the text of a ```text block
# that follows, with one empty line between them at most, or -none-.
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
        if {$tick eq "```" && [string trim $info] eq "tcl" && ![string match <!--* $prev]} {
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
            lappend out [list $i $j $body $want]
        }
        set i $j
    }
    return $out
}

set total 0
set marked 0
foreach file $files {
    set text [readfile $file]
    set lines [split $text \n]
    set at {}
    foreach b [blocks $lines] {
        lassign $b start end body want
        incr total
        set where "[string range $file [string length $root/] end]:[expr {$start + 1}]"
        lassign [run $body] c1 o1 e1
        if {$c1 != 0 || $e1 ne ""} {
            # The runner writes the message of an error to stdout, and
            # the trace to stderr.
            set msg [expr {$c1 != 0 ? [lindex [split [string trim $o1] \n] end] : [lindex [split [string trim $e1] \n] 0]}]
            skip $where "error: $msg"
            continue
        }
        if {$o1 eq ""} { skip $where "no output"; continue }
        if {[string match "*needs the capability*" $o1]} { skip $where "it catches the error of a capability"; continue }
        lassign [run $body] c2 o2 e2
        if {$c2 != 0 || $e2 ne "" || $o2 ne $o1} { skip $where "a second run differs"; continue }
        if {$want ne "-none-" && $o1 ne $want} { skip $where "the output differs from the text block"; continue }
        lappend at $start
        incr marked
        puts $where
    }
    if {$dry || ![llength $at]} continue
    foreach i [lsort -integer -decreasing $at] {
        set lines [linsert $lines $i "<!-- run -->"]
    }
    writefile $file [join $lines \n]
}
file delete -force $work
puts "$marked of $total blocks marked"
