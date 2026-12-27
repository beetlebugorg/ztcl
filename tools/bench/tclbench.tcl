# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs tclbench, the benchmark suite of the Tcl core
# (https://github.com/tcltk/tclbench), on ztcl and on tclsh. It checks
# that ztcl gives the result of tclsh in each benchmark, and prints the
# section of docs/performance.md for this machine.
#
#   ln -sf ztcl zig-out/bin/tclsh
#   zig-out/bin/tclsh tools/bench/tclbench.tcl build ?--prefix DIR?
#   zig-out/bin/tclsh tools/bench/tclbench.tcl run --ztcl PATH --tclsh NAME=PATH ...
#       ?--work DIR? ?--match GLOB? ?--machine TEXT?
#   zig-out/bin/tclsh tools/bench/tclbench.tcl report ?--work DIR?
#
# build: downloads the source of each Tcl release of `releases` at its
# core- tag from https://github.com/tcltk/tcl, and builds it in unix/
# with `./configure --prefix=DIR/tcl-VERSION --disable-shared`, `make`,
# and `make install`. Each machine builds its tclsh the same way. On
# Windows, build in win/ with `nmake -f makefile.vc release` and
# `nmake -f makefile.vc install INSTALLDIR=DIR\tcl-VERSION`.
#
# run: clones tclbench at the commit `tclbench_commit` into WORK and
# writes a copy of its libbench.tcl with one change, a recorder: after
# the first run of the body of each benchmark, the copy appends the
# name, the return code, the length of the result, and its first and
# last 200 characters to the file of the environment variable
# TCLBENCH_RESULTS. ztcl has no code of tclbench: the tool fetches it
# and changes the copy in WORK. The tool sets TCLBENCH_RESULTS in `env`
# before each `exec`, so the driver must pass `env` to its programs, as
# tclsh does, and ztcl as tclsh since ztcl#1633.
#
# For each interpreter and each .bench file, the tool runs the copy of
# libbench.tcl on the file as runbench.tcl does, with the iterations of
# runbench.tcl (5000, scaled down for a slow benchmark), and keeps the
# time of each benchmark in microseconds for each iteration. ztcl runs
# as tclsh9.1, a link (a copy on Windows) in WORK, so it has the
# capabilities of tclsh.
#
# The reference is the last --tclsh. A benchmark matches when ztcl and
# the reference both return with code 0 and the same record. Only the
# benchmarks that match get a time. The others are listed by name:
# "differs" (both ran, another result), "fails" (ztcl gave an error or
# no result, and the reference ran), and "not in the reference" (the
# reference gave an error, such as for a command that Tcl 9 removed).
# The ratios are the time of each tclsh divided by the time of ztcl,
# as geometric means over the matched benchmarks, in all and for each
# .bench file.
#
# run keeps its data in WORK: run.txt (the machine, the date, and the
# versions), data-NAME.txt (a line {file benchmark microseconds} for
# each time), and results-NAME.txt (the records). report prints the
# section of docs/performance.md again from that data, with no run.

set releases {8.6.16 9.0.5 9.1.0}
set tclbench_url https://github.com/tcltk/tclbench
set tclbench_commit dda1bacf8bd70ece37371d0309bf125501fd565c

# The lines that the recorder goes after in libbench.tcl.
set anchor "\tset code \[catch {uplevel \\#0 \$opts(-body)} res\]\n"
# The line that goes before the first run: the same seed of rand() in
# each interpreter, so that a benchmark with rand() gives the same result
# (the generator of ztcl is the one of Tcl, ztcl#1630).
set seed "\tcatch {expr {srand(1)}}\n"
# The recorder puts PID in place of the process ID in the result: a path
# of a temporary folder has the ID in its name.
set recorder {	if {[info exists ::env(TCLBENCH_RESULTS)]} {
	    set res [string map [list [pid] PID] $res]
	    set rf [open $::env(TCLBENCH_RESULTS) a]
	    fconfigure $rf -encoding utf-8
	    puts $rf [list $opts(-desc) $code [string length $res] \
		[string range $res 0 199] [string range $res end-199 end]]
	    close $rf
	}
}

proc usage {} {
    puts stderr "usage: tclbench.tcl build ?--prefix DIR?"
    puts stderr "       tclbench.tcl run --ztcl PATH --tclsh NAME=PATH ... ?--work DIR? ?--match GLOB? ?--machine TEXT?"
    puts stderr "       tclbench.tcl report ?--work DIR?"
    exit 2
}

proc build {argv} {
    set prefix [file normalize ~/opt]
    foreach {k v} $argv {
        switch -- $k {
            --prefix { set prefix [file normalize $v] }
            default { usage }
        }
    }
    if {$::tcl_platform(platform) eq "windows"} {
        puts stderr "build: on Windows, build each release in win/ with makefile.vc (see the head of this file)"
        exit 1
    }
    file mkdir $prefix/src
    foreach v $::releases {
        set tag core-[string map {. -} $v]
        set src $prefix/src/tcl-$v
        if {![file exists $src/unix/configure]} {
            file delete -force $src
            file mkdir $src
            exec curl -fsSL --retry 5 https://github.com/tcltk/tcl/archive/refs/tags/$tag.tar.gz -o $src.tar.gz
            exec tar -xzf $src.tar.gz -C $src --strip-components=1
        }
        set here [pwd]
        cd $src/unix
        exec ./configure --prefix=$prefix/tcl-$v --disable-shared >@ stdout 2>@ stderr
        exec make -j4 >@ stdout 2>@ stderr
        exec make install >@ stdout 2>@ stderr
        cd $here
        puts "tclsh $v: $prefix/tcl-$v/bin"
    }
}

# Reads the records of a results file: name -> {code length first last}.
proc records {file} {
    set got [dict create]
    if {![file exists $file]} { return $got }
    set f [open $file]
    fconfigure $f -encoding utf-8
    # A result with a newline puts its record on more than one line.
    set rec ""
    while {[gets $f line] >= 0} {
        append rec $line
        if {![info complete $rec] || [catch {llength $rec} n] || $n != 5} {
            append rec \n
            continue
        }
        lassign $rec name code len first last
        dict set got $name [list $code $len $first $last]
        set rec ""
    }
    close $f
    return $got
}

# Runs each .bench file in one interpreter, and writes DATA: a line
# {file name microseconds} for each benchmark with a time. The recorder
# writes the records of the results into RESULTS.
proc runOne {interp lib files results data log match} {
    file delete $results $data
    set ::env(TCLBENCH_RESULTS) $results
    set d [open $data w]
    fconfigure $d -encoding utf-8
    foreach file $files {
        set cmd [list $interp $lib -match $match -rmatch {} -autos 1 \
            -iters 5000 -interp $interp -errors 0 -threads 0 $file]
        if {[catch {exec {*}$cmd 2>>$log} out]} {
            set f [open $log a]
            puts $f "[file tail $file]: $out"
            close $f
            continue
        }
        if {[catch {dict size $out}]} continue
        dict for {name t} $out {
            if {[string is double -strict $t]} {
                puts $d [list [file rootname [file tail $file]] $name $t]
            }
        }
    }
    close $d
    unset ::env(TCLBENCH_RESULTS)
}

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

proc run {argv} {
    set work [file normalize tclbench-work]
    set ztcl ""
    set tclshs {}
    set match *
    set machine ""
    foreach {k v} $argv {
        switch -- $k {
            --ztcl { set ztcl [file normalize $v] }
            --tclsh {
                if {![regexp {^([^=]+)=(.+)$} $v -> name path]} usage
                lappend tclshs $name [file normalize $path]
            }
            --work { set work [file normalize $v] }
            --match { set match $v }
            --machine { set machine $v }
            default { usage }
        }
    }
    if {$ztcl eq "" || ![llength $tclshs]} usage
    if {$machine eq ""} { set machine [machine] }

    # tclbench at its commit, and the copy of libbench.tcl with the recorder.
    set src $work/tclbench
    if {![file exists $src/libbench.tcl]} {
        file mkdir $work
        exec git clone -q $::tclbench_url $src
    }
    exec git -C $src checkout -q $::tclbench_commit
    set f [open $src/libbench.tcl]
    set text [read $f]
    close $f
    set at [string first $::anchor $text]
    if {$at < 0 || [string first $::anchor $text [expr {$at + 1}]] >= 0} {
        puts stderr "run: libbench.tcl has not one place for the recorder"
        exit 1
    }
    set end [expr {$at + [string length $::anchor]}]
    set lib $work/libbench-results.tcl
    set f [open $lib w]
    puts -nonewline $f [string range $text 0 $at-1]$::seed$::anchor$::recorder[string range $text $end end]
    close $f
    set files [lsort [glob -directory $src/tcl *.bench]]

    # ztcl as tclsh9.1.
    file mkdir $work/bin
    if {$::tcl_platform(platform) eq "windows"} {
        set zlink $work/bin/tclsh91.exe
        file copy -force $ztcl $zlink
    } else {
        set zlink $work/bin/tclsh9.1
        file delete $zlink
        file link -symbolic $zlink $ztcl
    }

    # The facts of the run, for the report.
    set f [open $work/run.txt w]
    fconfigure $f -encoding utf-8
    puts $f [list machine $machine date [clock format [clock seconds] -format %Y-%m-%d] \
        tclsh [dict keys $tclshs] ztcl [exec $ztcl --version]]
    close $f

    set here [pwd]
    cd $src
    foreach {name path} [list ztcl $zlink {*}$tclshs] {
        puts stderr "running $name: $path"
        runOne $path $lib $files $work/results-$name.txt $work/data-$name.txt $work/errors-$name.txt $match
    }
    cd $here
    report [list --work $work]
}

# The time of each benchmark of a data file: name -> {file microseconds}.
proc data {file} {
    set got [dict create]
    if {![file exists $file]} { return $got }
    set f [open $file]
    fconfigure $f -encoding utf-8
    while {[gets $f line] >= 0} {
        lassign $line bench name t
        dict set got $name [list $bench $t]
    }
    close $f
    return $got
}

# The geometric mean of a list of ratios, or "-" for an empty list.
proc gmean {list} {
    if {![llength $list]} { return - }
    set sum 0.0
    foreach q $list { set sum [expr {$sum + log($q)}] }
    return [format %.2f [expr {exp($sum / [llength $list])}]]
}

proc report {argv} {
    set work [file normalize tclbench-work]
    foreach {k v} $argv {
        switch -- $k {
            --work { set work [file normalize $v] }
            default { usage }
        }
    }
    set f [open $work/run.txt]
    fconfigure $f -encoding utf-8
    set facts [read $f]
    close $f
    set tclshs [dict get $facts tclsh]
    set ref [lindex $tclshs end]
    foreach name [list ztcl {*}$tclshs] {
        dict set recs $name [records $work/results-$name.txt]
        dict set times $name [data $work/data-$name.txt]
    }

    # The comparison with the reference.
    set refrecs [dict get $recs $ref]
    set zrecs [dict get $recs ztcl]
    set matched {}
    set differs {}
    set fails {}
    set notref {}
    foreach name [lsort -dictionary [dict keys $refrecs]] {
        set r [dict get $refrecs $name]
        if {[lindex $r 0] != 0 || ![dict exists $times $ref $name]} {
            lappend notref $name
            continue
        }
        if {![dict exists $zrecs $name] || [lindex [dict get $zrecs $name] 0] != 0} {
            lappend fails $name
        } elseif {[dict get $zrecs $name] ne $r} {
            lappend differs $name
        } elseif {![dict exists $times ztcl $name]} {
            lappend fails $name
        } else {
            lappend matched $name
        }
    }
    foreach name [lsort -dictionary [dict keys $zrecs]] {
        if {![dict exists $refrecs $name]} { lappend notref $name }
    }

    # The ratio of the time of each tclsh to the time of ztcl for each
    # matched benchmark, in all and for each .bench file.
    set ratios [dict create]
    set benches [dict create]
    foreach name $matched {
        lassign [dict get $times ztcl $name] bench zt
        set zt [expr {max($zt, 1e-9)}]
        dict lappend benches $bench $name
        foreach v $tclshs {
            if {![dict exists $times $v $name]} continue
            set q [expr {[lindex [dict get $times $v $name] 1] / $zt}]
            dict lappend ratios all,$v $q
            dict lappend ratios $bench,$v $q
        }
    }
    set get {apply {{d k} {expr {[dict exists $d $k] ? [dict get $d $k] : {}}}}}

    set vers [lmap v $tclshs {string cat "tclsh $v"}]
    puts "[dict get $facts machine]. [dict get $facts ztcl], [join $vers {, }]. tclbench [string range $::tclbench_commit 0 7], [dict get $facts date]."
    puts ""
    set total [expr {[llength $matched] + [llength $differs] + [llength $fails]}]
    puts "Of the $total benchmarks that tclsh $ref runs with no error and times, ztcl gives the same result in [llength $matched], another result in [llength $differs], and an error or no time in [llength $fails]. [llength $notref] more give an error or no time in tclsh $ref."
    puts ""
    puts "Each number is the time of tclsh divided by the time of ztcl: above 1, ztcl is faster. It is the geometric mean over the benchmarks with the same result."
    puts ""
    puts "| File | Benchmarks | [join $vers { | }] |"
    puts "|---|---:|[string repeat ---:| [llength $vers]]"
    puts "| **All** | [llength $matched] | [join [lmap v $tclshs {gmean [{*}$get $ratios all,$v]}] { | }] |"
    foreach bench [lsort [dict keys $benches]] {
        puts "| $bench | [llength [dict get $benches $bench]] | [join [lmap v $tclshs {gmean [{*}$get $ratios $bench,$v]}] { | }] |"
    }
    puts ""
    foreach {title list} [list "Another result" $differs "An error or no time in ztcl" $fails "An error or no time in tclsh $ref" $notref] {
        if {![llength $list]} continue
        puts "$title: [join [lmap n $list {string cat `$n`}] {, }]."
        puts ""
    }
    puts "<details><summary>The time of each benchmark</summary>"
    puts ""
    puts "Microseconds for each iteration. Lower is faster."
    puts ""
    puts "| Benchmark | ztcl | [join $vers { | }] |"
    puts "|---|---:|[string repeat ---:| [llength $vers]]"
    foreach name $matched {
        set row [list [format %.2f [lindex [dict get $times ztcl $name] 1]]]
        foreach v $tclshs {
            lappend row [expr {[dict exists $times $v $name] ? [format %.2f [lindex [dict get $times $v $name] 1]] : "-"}]
        }
        puts "| `$name` | [join $row { | }] |"
    }
    puts ""
    puts "</details>"
}

switch -- [lindex $argv 0] {
    build { build [lrange $argv 1 end] }
    run { run [lrange $argv 1 end] }
    report { report [lrange $argv 1 end] }
    default { usage }
}
