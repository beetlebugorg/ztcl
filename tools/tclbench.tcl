# SPDX-License-Identifier: BSD-2-Clause
#
# Runs tclbench, the benchmark suite of the Tcl core
# (https://github.com/tcltk/tclbench), on ztcl and on tclsh. It checks
# that ztcl gives the result of tclsh in each benchmark, and prints the
# section of docs/performance.md for this machine.
#
#   ln -sf ztcl zig-out/bin/tclsh
#   zig-out/bin/tclsh tools/tclbench.tcl build ?--prefix DIR?
#   zig-out/bin/tclsh tools/tclbench.tcl run --ztcl PATH --tclsh NAME=PATH ...
#       ?--work DIR? ?--match GLOB? ?--machine TEXT?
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
# The summary is the geometric mean of the ratio of the time of the
# reference to the time of ztcl over the matched benchmarks.

set releases {8.6.16 9.0.5 9.1.0}
set tclbench_url https://github.com/tcltk/tclbench
set tclbench_commit dda1bacf8bd70ece37371d0309bf125501fd565c

# The lines that the recorder goes after in libbench.tcl.
set anchor "\tset code \[catch {uplevel \\#0 \$opts(-body)} res\]\n"
set recorder {	if {[info exists ::env(TCLBENCH_RESULTS)]} {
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
            exec curl -fsSL https://github.com/tcltk/tcl/archive/refs/tags/$tag.tar.gz -o $src.tar.gz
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
    while {[gets $f line] >= 0} {
        if {[catch {lassign $line name code len first last}]} continue
        dict set got $name [list $code $len $first $last]
    }
    close $f
    return $got
}

# Runs each .bench file in one interpreter. Gives name -> microseconds,
# and writes the records of the results into RESULTS.
proc runOne {interp lib files results log match} {
    file delete $results
    set ::env(TCLBENCH_RESULTS) $results
    set times [dict create]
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
            if {[string is double -strict $t]} { dict set times $name $t }
        }
    }
    unset ::env(TCLBENCH_RESULTS)
    return $times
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
    set at [expr {$at + [string length $::anchor]}]
    set lib $work/libbench-results.tcl
    set f [open $lib w]
    puts -nonewline $f [string range $text 0 $at-1]$::recorder[string range $text $at end]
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

    set here [pwd]
    cd $src
    set interps [list ztcl $zlink {*}$tclshs]
    foreach {name path} $interps {
        puts stderr "running $name: $path"
        dict set times $name [runOne $path $lib $files $work/results-$name.txt $work/errors-$name.txt $match]
        dict set recs $name [records $work/results-$name.txt]
    }
    cd $here

    # The comparison with the reference.
    set ref [lindex $tclshs end-1]
    set refrecs [dict get $recs $ref]
    set zrecs [dict get $recs ztcl]
    set matched {}
    set differs {}
    set fails {}
    set notref {}
    foreach name [lsort -dictionary [dict keys $refrecs]] {
        set r [dict get $refrecs $name]
        if {[lindex $r 0] != 0} { lappend notref $name; continue }
        if {![dict exists $zrecs $name] || [lindex [dict get $zrecs $name] 0] != 0} {
            lappend fails $name
        } elseif {[dict get $zrecs $name] ne $r} {
            lappend differs $name
        } elseif {![dict exists $times ztcl $name] || ![dict exists $times $ref $name]} {
            lappend fails $name
        } else {
            lappend matched $name
        }
    }
    foreach name [lsort -dictionary [dict keys $zrecs]] {
        if {![dict exists $refrecs $name]} { lappend notref $name }
    }

    # The page section.
    set vers [lmap {name path} $tclshs {string cat "tclsh $name"}]
    puts "Machine: $machine. Date: [clock format [clock seconds] -format %Y-%m-%d]. tclbench [string range $::tclbench_commit 0 7]."
    puts ""
    puts "Of [expr {[llength $matched] + [llength $differs] + [llength $fails]}] benchmarks that the reference ([lindex $vers end]) runs, [llength $matched] match, [llength $differs] differ, and [llength $fails] fail in ztcl. [llength $notref] more give an error in the reference."
    puts ""
    set logsum 0.0
    foreach name $matched {
        set logsum [expr {$logsum + log([dict get $times $ref $name] / max([dict get $times ztcl $name], 1e-9))}]
    }
    if {[llength $matched]} {
        puts [format "Geometric mean of the time of %s divided by the time of ztcl over the matched benchmarks: %.2f." [lindex $vers end] [expr {exp($logsum / [llength $matched])}]]
        puts ""
    }
    foreach {title list} [list Differ $differs Fail $fails "Not in the reference" $notref] {
        if {![llength $list]} continue
        puts "$title: [join [lmap n $list {string cat `$n`}] {, }]."
        puts ""
    }
    puts "Microseconds for each iteration. Lower is faster."
    puts ""
    puts "| Benchmark | ztcl | [join $vers { | }] |"
    puts "|---|---|[string repeat ---| [llength $vers]]"
    foreach name $matched {
        set row [list [format %.2f [dict get $times ztcl $name]]]
        foreach {tname path} $tclshs {
            lappend row [expr {[dict exists $times $tname $name] ? [format %.2f [dict get $times $tname $name]] : "-"}]
        }
        puts "| `$name` | [join $row { | }] |"
    }
}

switch -- [lindex $argv 0] {
    build { build [lrange $argv 1 end] }
    run { run [lrange $argv 1 end] }
    default { usage }
}
