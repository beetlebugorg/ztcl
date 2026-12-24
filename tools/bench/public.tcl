# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the benchmarks whose numbers stand on the public pages of ztcl and
# writes one TSV with the release, the commit, and the computer, so the
# pages can be rebuilt from it. It drives the tools that already exist and
# keeps each tool's own output file beside the summary.
#
#   zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh tools/bench/public.tcl \
#       --ztcl PATH [--tclsh NAME=PATH ...] [--machine TEXT] [--out DIR] \
#       [--rounds N] [--only LIST] [--quick]
#
# --ztcl    the ztcl program to measure. The default is zig-out/bin/ztcl.
# --tclsh   a reference tclsh, as NAME=PATH, more than once. tclbench and
#           the AWFY comparison need at least one.
# --machine a line that names the computer. The default reads /proc/cpuinfo
#           or sysctl, as tclbench does.
# --out     the folder for the results. The default is zig-out/public.
# --rounds  the rounds of the benches that vary, tclbench and the start.
#           The default is 3. The sizes are the same for each build, and the
#           AWFY run repeats itself to a 5 % spread, so each of those runs
#           once however many rounds are asked.
# --only    a comma list of the benches to run, from start, tclbench, awfy,
#           and size. The default is all of them.
# --quick   one round with small inputs: tclbench on one file, AWFY with
#           --check, the sizes with --quick, and a start of 5 runs. It is a
#           smoke test for the script, not a source of numbers.
#
# The summary is OUT/public.tsv: comment lines of the facts of the run, and
# then one row for each number, with the columns
# bench, metric, group, unit, value, round, ok, and note. A bench that
# fails writes a row with ok 0 and the reason, and the run goes on, so one
# broken bench does not lose the rest. tclbench writes OUT/tclbench-rN.md,
# the AWFY run writes OUT/awfy-results.tsv, and the sizes write OUT/size/.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $root tools lib measure.tcl]

# The command that runs a tool of tools/bench in a fresh ztcl, with the
# capabilities that the tools need. It is this same program, not the ztcl
# under test, so the driver works even when the ztcl under test is a build
# for another machine.
set RUNNER [list [info nameofexecutable] --allow file,channels,exec,socket,clock,env --tclsh]

# The whole contents of a file.
proc read_file {path} {
    set f [open $path]
    set t [read $f]
    close $f
    return $t
}

# A line that names the computer, as tclbench's machine proc does.
proc machine {} {
    set os "$::tcl_platform(os) $::tcl_platform(osVersion) $::tcl_platform(machine)"
    set cpu ""
    if {[file readable /proc/cpuinfo]} {
        set f [open /proc/cpuinfo]
        set text [read $f]
        close $f
        foreach key {{model name} Model} {
            if {[regexp -line "^$key\\s*:\\s*(.+)$" $text -> cpu]} break
        }
    } elseif {$::tcl_platform(os) eq "Darwin"} {
        catch {set cpu [exec sysctl -n machdep.cpu.brand_string]}
    } elseif {[info exists ::env(PROCESSOR_IDENTIFIER)]} {
        set cpu $::env(PROCESSOR_IDENTIFIER)
    }
    return [string trim "$cpu, $os" ", "]
}

# The geometric mean of a list of ratios, or "" for an empty list.
proc geomean {ratios} {
    if {![llength $ratios]} {return ""}
    set sum 0.0
    foreach r $ratios {set sum [expr {$sum + log($r)}]}
    return [expr {exp($sum / [llength $ratios])}]
}

# One row of the summary. value and note are printed as given.
proc row {bench metric group unit value round ok note} {
    lappend ::ROWS [list $bench $metric $group $unit $value $round $ok $note]
}

# The command of the ztcl under test with no extra flags, for a plain run.
proc ztclcmd {args} {
    return [list $::ZTCL {*}$args]
}

# start: the wall ms of `puts hi`, the median of a batch, once for each
# round. It also records the user instructions when perf can count, and
# the start of each reference tclsh as context for the reader.
proc do_start {} {
    set hi [file join $::OUT hi.tcl]
    set f [open $hi w]
    puts $f "puts hi"
    close $f
    set batch [expr {$::QUICK ? 5 : 21}]
    for {set r 1} {$r <= $::ROUNDS} {incr r} {
        set times {}
        for {set i 0} {$i < $batch} {incr i} {
            lappend times [measure::wall_ms [list $::ZTCL $hi]]
        }
        row start wall_ms ztcl ms [format %.3f [measure::median $times]] $r 1 "median of $batch"
        set ins [measure::instructions [list $::ZTCL $hi]]
        if {$ins ne ""} {row start instructions ztcl Minstr $ins $r 1 ""}
    }
    foreach {name path} $::TCLSH {
        set times {}
        for {set i 0} {$i < $batch} {incr i} {
            lappend times [measure::wall_ms [list $path $hi]]
        }
        row start wall_ms "tclsh $name" ms [format %.3f [measure::median $times]] 1 1 "reference, median of $batch"
    }
}

# tclbench: the speed against each reference tclsh. It runs the run step and
# then the report step, saves the report, and parses the count of matched
# benchmarks and the All row of geometric means.
proc do_tclbench {} {
    if {![llength $::TCLSH]} {
        row tclbench run all - - 1 0 "needs at least one --tclsh"
        return
    }
    set work [file join $::OUT tclbench.work]
    set match {}
    if {$::QUICK} {set match [list --match *list*]}
    set tclshargs {}
    foreach {name path} $::TCLSH {lappend tclshargs --tclsh $name=$path}
    for {set r 1} {$r <= $::ROUNDS} {incr r} {
        if {[catch {
            exec -ignorestderr {*}$::RUNNER [file join $::root tools bench tclbench.tcl] run \
                --ztcl $::ZTCL {*}$tclshargs --work $work --machine $::MACHINE {*}$match
        } err]} {
            row tclbench run all - - $r 0 [oneline $err]
            continue
        }
        if {[catch {
            exec -ignorestderr {*}$::RUNNER [file join $::root tools bench tclbench.tcl] report --work $work
        } rep]} {
            row tclbench report all - - $r 0 [oneline $rep]
            continue
        }
        set rf [open [file join $::OUT tclbench-r$r.md] w]
        puts $rf $rep
        close $rf
        parse_tclbench $rep $r
    }
}

# Reads a count and the All row of geometric means out of a tclbench report.
proc parse_tclbench {text round} {
    if {[regexp {same result in (\d+)} $text -> matched]} {
        row tclbench same_result all count $matched $round 1 ""
    }
    set vers {}
    foreach line [split $text \n] {
        if {[regexp {^\| File \| Benchmarks \|(.*)\|$} $line -> rest]} {
            set vers [lmap v [split $rest |] {string trim $v}]
            set vers [lsearch -all -inline -not $vers ""]
        } elseif {[regexp {^\| \*\*All\*\* \| \d+ \|(.*)\|$} $line -> rest]} {
            set vals [lmap v [split $rest |] {string trim $v}]
            set vals [lsearch -all -inline -not $vals ""]
            foreach v $vers val $vals {
                if {$v eq "" || $val eq "" || $val eq "-"} continue
                row tclbench geomean $v ratio $val $round 1 "time of tclsh over time of ztcl"
            }
        }
    }
}

# awfy: the Are-We-Fast-Yet comparison. The run writes its own results.tsv
# with the spread. This copies that file and computes the geometric mean of
# the time ratio against the baseline language.
proc do_awfy {} {
    set tclshargs {}
    foreach {name path} $::TCLSH {lappend tclshargs --tclsh $name=$path}
    set src [file join $::root bench compare results.tsv]
    set before 0
    catch {set before [file mtime $src]}
    set args [list {*}$::RUNNER [file join $::root bench compare run.tcl] {*}$tclshargs]
    if {$::QUICK} {lappend args --check}
    if {[catch {exec -ignorestderr {*}$args} err]} {
        row awfy run all - - 1 0 [oneline $err]
        return
    }
    if {![file exists $src] || [file mtime $src] <= $before} {
        row awfy results all - - 1 0 "the run wrote no fresh results.tsv (--check writes none)"
        return
    }
    set dst [file join $::OUT awfy-results.tsv]
    file copy -force $src $dst
    row awfy artifact all file $dst 1 1 "the full table with the spread"
    parse_awfy $src
}

# Reads results.tsv, finds the baseline language, and records the geometric
# mean of baseline time over ztcl time across the tasks.
proc parse_awfy {path} {
    set f [open $path]
    set text [read $f]
    close $f
    set baseline ""
    set med [dict create]
    foreach line [split $text \n] {
        if {[regexp {^# baseline\t(.+)$} $line -> b]} {set baseline [string trim $b]; continue}
        if {[string match "#*" $line] || $line eq ""} continue
        if {[regexp {^task\t} $line]} continue
        set c [split $line \t]
        if {[llength $c] < 5} continue
        lassign $c task family lang unit value
        if {$unit ne "ms"} continue
        dict set med $task $lang $value
    }
    if {$baseline eq ""} {
        row awfy geomean_time all - - 1 0 "no baseline line in results.tsv"
        return
    }
    set ratios {}
    dict for {task langs} $med {
        if {[dict exists $langs ztcl] && [dict exists $langs $baseline]} {
            set z [dict get $langs ztcl]
            set b [dict get $langs $baseline]
            if {$z > 0} {lappend ratios [expr {double($b) / $z}]}
        }
    }
    set g [geomean $ratios]
    if {$g eq ""} {
        row awfy geomean_time $baseline ratio - 1 0 "no shared tasks with ztcl"
    } else {
        row awfy geomean_time $baseline ratio [format %.3f $g] 1 1 "over [llength $ratios] tasks, baseline time over ztcl time"
    }
}

# size: the size of the program and of each module, from size-report.tcl,
# which writes size.tsv. This passes the numbers through to the summary.
proc do_size {} {
    set dir [file join $::OUT size]
    file delete -force $dir
    set args [list {*}$::RUNNER [file join $::root tools bench size-report.tcl] --out $dir]
    if {$::QUICK} {lappend args --quick}
    if {[catch {exec -ignorestderr {*}$args} err]} {
        row size run all - - 0 0 [oneline $err]
    }
    set tsv [file join $dir size.tsv]
    if {![file exists $tsv]} {
        row size results all - - 0 0 "no size.tsv was written"
        return
    }
    set f [open $tsv]
    set text [read $f]
    close $f
    foreach line [split $text \n] {
        if {[string match "#*" $line] || $line eq ""} continue
        set c [split $line \t]
        if {[llength $c] < 2} continue
        lassign $c name bytes
        if {![string is entier -strict $bytes]} continue
        row size bytes $name bytes $bytes 0 1 ""
    }
}

# The first line of a message, trimmed, so a long error stays on one row.
proc oneline {text} {
    return [string range [string trim [lindex [split $text \n] 0]] 0 200]
}

# --- arguments ---
set ZTCL [file join $root zig-out bin ztcl]
set TCLSH {}
set MACHINE ""
set OUT [file join $root zig-out public]
set ROUNDS 3
set QUICK 0
set only {start tclbench awfy size}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        --ztcl {set ZTCL [lindex $argv [incr i]]}
        --tclsh {
            set pair [lindex $argv [incr i]]
            set at [string first = $pair]
            if {$at < 0} {puts stderr "--tclsh wants NAME=PATH"; exit 2}
            lappend TCLSH [string range $pair 0 $at-1] [string range $pair $at+1 end]
        }
        --machine {set MACHINE [lindex $argv [incr i]]}
        --out {set OUT [lindex $argv [incr i]]}
        --rounds {set ROUNDS [lindex $argv [incr i]]}
        --only {set only [split [lindex $argv [incr i]] ,]}
        --quick {set QUICK 1}
        default {puts stderr "unknown argument: $a"; exit 2}
    }
}
if {$QUICK} {set ROUNDS 1}
if {$MACHINE eq ""} {set MACHINE [machine]}
if {![file executable $ZTCL]} {
    puts stderr "no ztcl program at $ZTCL (give one with --ztcl)"
    exit 1
}
file mkdir $OUT

# The facts of the run. The release is the first line of ztcl --version.
set release "unknown"
catch {set release [string trim [lindex [split [exec $ZTCL --version] \n] 0]]}
set commit "unknown"
catch {set commit [string trim [exec git -C $root rev-parse HEAD]]}
set load ""
catch {set load [lindex [split [string trim [read_file /proc/loadavg]]] 0]}
set nproc ""
catch {set nproc [string trim [exec nproc]]}

set ::ROWS {}

# Run each selected bench. Each one catches its own failures.
foreach b $only {
    switch -- $b {
        start {do_start}
        tclbench {do_tclbench}
        awfy {do_awfy}
        size {do_size}
        default {puts stderr "unknown bench in --only: $b"}
    }
}

# Write the summary.
set out [file join $OUT public.tsv]
set f [open $out w]
puts $f "# repo\tztcl"
puts $f "# release\t$release"
puts $f "# commit\t$commit"
puts $f "# computer\t$MACHINE"
puts $f "# date\t[clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone UTC]"
puts $f "# nproc\t$nproc"
puts $f "# load_start\t$load"
puts $f "# quick\t$QUICK"
puts $f "# rounds\t$ROUNDS"
puts $f "# ztcl\t$ZTCL"
puts $f "# tclsh\t$TCLSH"
puts $f "bench\tmetric\tgroup\tunit\tvalue\tround\tok\tnote"
foreach r $::ROWS {puts $f [join $r \t]}
close $f
puts "wrote [llength $::ROWS] rows to $out"
