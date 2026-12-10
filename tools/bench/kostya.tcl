# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs programs of kostya/benchmarks on ztcl and on a tclsh.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/kostya.tcl [--only bf|bf_oo|base64] [--mem BYTES] [--no-jit] [--no-jit-tier2] [-r ztcl] [-t [NAME=]tclsh ...]
#
# Programs: `bf.tcl bench.b`, `bf_oo.tcl bench.b`, and `base64/test.tcl`.
# For each one and each `ztcl` program, the tool prints the output, the user
# instruction count (`perf stat -e instructions:u`), and the peak resident
# memory (`/usr/bin/time -f %M`; 0 when that program is absent). Then, for
# each tclsh, it prints the ratio of the counts (ztcl over the tclsh) and
# whether the outputs are equal. The `base64` output has two time fields.
# The tool removes them before it compares.
#
# Each -t adds a tclsh, such as -t 8.6=PATH -t 9.1=PATH. Its label is
# tclsh-NAME, or tclsh with no NAME. With no -t, it uses tclsh on the
# PATH.
#
# ztcl runs with the JIT on. `--no-jit` turns it off, and
# `--no-jit-tier2` turns tier 2 off.
#
# The files come from tools/fetch/fetch-kostya.tcl. Each run happens in a
# temporary folder that holds a copy of the files and a wrapper script.
# The wrapper sets `::env(QUIET)`, so `bf.tcl` prints its checksum. It
# sets the variable the same way for each `ztcl` program and changes no file. In
# Tcl 9 it also lets the `package require Tcl 8.6` of each program pass.
# ztcl runs with the capability list of the programs, the root folder of
# the temporary folder, and the default network policy `loopback`. The
# programs call `socket` inside `catch`, and no server listens.
#
# Run the tool under the memory cap of AGENTS.md.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file join $here .. zig-out bin ztcl]
set tclshs {}
set only {bf bf_oo base64}
set mem {}
set jit {}
set usage "usage: kostya.tcl \[--only name\] \[--mem bytes\] \[--no-jit\] \[--no-jit-tier2\] \[-r ztcl\] \[-t \[NAME=\]tclsh ...\]"
while {[llength $argv]} {
    set argv [lassign $argv o]
    switch -- $o {
        --only {set argv [lassign $argv only]}
        --mem {set argv [lassign $argv mem]}
        --no-jit {set jit --no-jit}
        --no-jit-tier2 {set jit --no-jit-tier2}
        -r {set argv [lassign $argv ztcl]}
        -t {set argv [lassign $argv t]; lappend tclshs $t}
        default {puts stderr $usage; exit 2}
    }
}
if {[file pathtype $ztcl] ne "absolute"} {set ztcl [file join [pwd] $ztcl]}
set src [fetch::kostya [file dirname $here]]
set work [run::tmpdir kostya]
foreach f {brainfuck/bf.tcl brainfuck/bf_oo.tcl brainfuck/bench.b base64/test.tcl} {
    file copy -force [file join $src $f] $work
}
set f [open $work/wrap.tcl w]
puts -nonewline $f {set ::env(QUIET) 1
# Each program starts with `package require Tcl 8.6`, which Tcl 9 refuses.
# In Tcl 9 the wrapper asks for 8.6- in its place.
if {[package vsatisfies [info patchlevel] 9-]} {
    rename package ::tcl_package
    proc package {args} {
        if {$args eq {require Tcl 8.6}} {set args {require Tcl 8.6-}}
        tailcall ::tcl_package {*}$args
    }
}
set argv [lassign $argv prog]
source $prog
}
close $f
if {$mem eq ""} {set mem 2147483648}
if {![llength $tclshs]} {set tclshs tclsh}
# The label of a -t word: tclsh-NAME or tclsh.
proc label {w} {
    if {[string first = $w] >= 0} {return tclsh-[lindex [split $w =] 0]}
    return tclsh
}
proc tclshPath {w} {
    set i [string first = $w]
    expr {$i >= 0 ? [string range $w [expr {$i + 1}] end] : $w}
}

# Runs a command in the work folder with perf: gives the status, the
# instruction count, and the peak resident memory. The output and the
# standard error go to out.NAME.LABEL and err.NAME.LABEL.
proc measure {name label args} {
    set out $::work/out.$name.$label
    set err $::work/err.$name.$label
    set cmd [list ::exec]
    set rss $::work/rss.$name.$label
    if {[file executable /usr/bin/time]} {lappend cmd /usr/bin/time -f %M -o $rss}
    lappend cmd perf stat -x, -e instructions:u -o $out.perf -- {*}$args > $out 2> $err
    set old [pwd]
    cd $::work
    set rc 0
    if {[catch $cmd - opts]} {set rc [run::status $opts]}
    cd $old
    set n 0
    if {[file exists $out.perf]} {
        foreach line [split [run::read $out.perf] \n] {
            set f [split $line ,]
            if {[llength $f] > 2 && [string first instructions [lindex $f 2]] >= 0 && [string is integer -strict [lindex $f 0]]} {
                set n [lindex $f 0]
            }
        }
    }
    set kb 0
    if {[file exists $rss]} {
        set last [lindex [split [string trim [run::read $rss]] \n] end]
        if {[string is integer -strict $last]} {set kb $last}
    }
    return [list $rc $n [expr {$kb * 1024}]]
}
# The output of a run without the time fields.
proc normal {path} {
    set lines {}
    set text [run::read $path]
    if {[string index $text end] eq "\n"} {set text [string range $text 0 end-1]} elseif {$text eq ""} {return ""}
    foreach l [split $text \n] {lappend lines [regsub {, [0-9.e-]*$} $l ""]}
    join $lines \n
}

set status 0
foreach name $only {
    switch -- $name {
        bf {set pargs {bf.tcl bench.b}}
        bf_oo {set pargs {bf_oo.tcl bench.b}}
        base64 {set pargs {test.tcl}}
        default {puts stderr "unknown program $name"; exit 2}
    }
    puts "== $name"
    set stat(ztcl) [measure $name ztcl $ztcl {*}$jit --tcl 8.6 --compute 100000000000 --mem $mem \
        --allow package,interp,clock,channels,file,event,socket,exec \
        --root $work --tclsh wrap.tcl {*}$pargs]
    set labels ztcl
    foreach t $tclshs {
        set l [label $t]
        set stat($l) [measure $name $l [tclshPath $t] wrap.tcl {*}$pargs]
        lappend labels $l
    }
    foreach l $labels {
        lassign $stat($l) rc ins rss
        puts "-- $l: exit=$rc instructions=$ins peak_rss_bytes=$rss"
        set o [normal $work/out.$name.$l]
        if {[file size $work/out.$name.$l] > 0} {puts $o}
        set errText [run::read $work/err.$name.$l]
        if {$errText ne ""} {
            puts "(stderr)"
            puts -nonewline [string range $errText 0 399]
        }
    }
    lassign $stat(ztcl) rcZ insZ
    set nz [normal $work/out.$name.ztcl]
    foreach l $labels {
        if {$l eq "ztcl"} continue
        lassign $stat($l) rcT insT
        if {$nz eq [normal $work/out.$name.$l] && $rcZ == 0} {
            set same equal
        } else {
            set same DIFFER
            set status 1
        }
        set ratio [expr {$insT ? [format %.2f [expr {double($insZ) / $insT}]] : "n/a"}]
        puts "-- ratio ztcl/$l instructions: $ratio  outputs: $same"
    }
}
file delete -force $work
exit $status
