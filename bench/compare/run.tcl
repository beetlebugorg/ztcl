# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the comparison benchmarks: the same tasks in ztcl, one or more
# tclsh releases, Python, Go, and Zig.
#
# Run from the root of the repository, after `zig build -Doptimize=ReleaseFast`:
#
#   zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh bench/compare/run.tcl           # the full run, about 15 minutes
#   zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh bench/compare/run.tcl --check   # small inputs, output check only
#
# `--tclsh [NAME=]PATH` names a tclsh, and more than one can be given, such
# as `--tclsh 8.6=/opt/tcl8.6/bin/tclsh8.6 --tclsh 9.1=/opt/tcl9.1/bin/tclsh9.1`.
# Each one is a language of its own, `tclshNAME`. With no NAME, the name is
# the version that the tclsh gives, such as 9.1. The newest tclsh is the
# baseline of the charts: the `baseline` line of the results names it.
#
# Before the first round, a pre-flight check stops the run when the load
# average is over 1.0 or another process uses more than 10 % of a CPU. It
# waits up to --wait-quiet seconds for the load to fall, and --force skips
# the stop. A warm-up round (--warmup) runs each program once and checks the
# outputs. Its times are not kept.
#
# The runner makes the inputs (gen.tcl), builds the Go and Zig programs,
# and runs each program in rounds. A round runs each task once in each
# language, in a new order, so the load of the machine falls on all
# languages alike. After 5 rounds, it goes on until the interquartile
# range of each time is at most 5 % of its median, or until 15 rounds.
#
# Each time is the wall clock of the whole process in milliseconds, from
# the start of the process to its exit, so it includes the start of the
# runtime. The http task gives requests for each second. Each task must
# give the same output in each language. The runner stops if it does not.
#
# The results go to bench/compare/results.tsv, with the CPU, the OS, the
# versions, and the load average in its comment lines. chart.tcl makes the
# charts from that file. The runner needs the capabilities file, channels,
# exec, socket, clock, and env, and the programs nice, taskset (with
# --taskset), uname, nproc, and git.

set here [file dirname [file normalize [info script]]]
set root [file dirname [file dirname $here]]
set work [file join $here .work]
source [file join $root tools lib rng.tcl]
source [file join $root tools lib fetch.tcl]

# The languages, in the order of the charts. "tclsh" stands for each
# tclsh of --tclsh, as tclshNAME.
set LANGS {ztcl ztcl-nojit tclsh python go zig}

# task {family unit argument-at-scale-1 argument-for-check}. An argument
# of "-" means the data folder.
set TASKS {
    base64 {data ms - -}
    json {data ms - -}
    csv {data ms - -}
    csv_lib {data ms - -}
    weblog {text ms - -}
    wordfreq {text ms - -}
    strfmt {text ms 1000000 10000}
    template {text ms 100000 1000}
    sort_int {sort ms - -}
    sort_str {sort ms - -}
    http {net req/s 3 0.5}
    tls {net ms 20 2}
    hello {start ms - -}
    fib {micro ms 30 20}
    nbody {micro ms 50000 1000}
    awfy_richards {awfy ms 3 1}
    awfy_deltablue {awfy ms {3 1000} {1 100}}
    awfy_json {awfy ms 10 1}
    awfy_havlak {awfy ms {1 1 0 3} {1 1 0 1}}
    awfy_cd {awfy ms {1 10} {1 2}}
    awfy_list {awfy ms 1500 2}
    awfy_bounce {awfy ms 1500 2}
    awfy_mandelbrot {awfy ms 500 1}
    awfy_nbody {awfy ms 250000 1}
    awfy_permute {awfy ms 1000 2}
    awfy_queens {awfy ms 1000 2}
    awfy_sieve {awfy ms 1000 2}
    awfy_storage {awfy ms 1000 2}
    awfy_towers {awfy ms 300 2}
}

# The pairs {task lang} that a language has no program for, with the
# reason for the notes. main adds the tasks of tclsh that need a package
# of --tcl-deps.
set MISSING {}
# The programs of Are We Fast Yet (#2469) have Tcl ports only.
foreach task [dict keys $TASKS] {
    if {[string match awfy_* $task]} {
        foreach lang {python go zig} {
            dict set MISSING [list $task $lang] "Are We Fast Yet has a Tcl port only"
        }
    }
}

# csv_lib compares the package csv of tcllib in tclsh with the same
# names on ztcl::csv (#1593): Tcl only.
foreach lang {python go zig} {
    dict set MISSING [list csv_lib $lang] "the task measures the package csv of Tcl"
}

# The tasks of tclsh that need a package outside the core of Tcl.
set TCL_DEPS {
    json {json "the core of Tcl has no JSON parser; give tcllib with --tcl-deps"}
    csv_lib {csv "the core of Tcl has no CSV parser; give tcllib with --tcl-deps"}
    tls {tls "the core of Tcl has no TLS; give tcltls with --tcl-deps"}
}

# The pre-flight check: the largest 1-minute load average, and the
# largest CPU share of one other process over the sample.
set MAX_LOAD 1.0
set MAX_PROC_CPU 0.10

# The prefix of each measured program and of each helper process (the
# load client and the TLS server): nice, and taskset with --taskset.
set PIN {nice -n 10}
set AUX {nice -n 10}

set ZTCL_ALLOW channels,file,package
set ZTCL_ALLOW_NET channels,file,package,socket,event

proc die {msg} {
    puts stderr $msg
    exit 1
}

proc readfile {path} {
    set f [open $path r]
    set data [read $f]
    close $f
    return $data
}

# The first line that a program prints with a version, or "missing (...)".
proc version {cmd} {
    if {[catch {exec {*}$cmd < /dev/null 2>@1} out]} {
        if {$out eq ""} {return "missing"}
    }
    return [lindex [split [string trim $out] \n] 0]
}

proc cpu_model {} {
    if {![catch {readfile /proc/cpuinfo} data]} {
        foreach line [split $data \n] {
            if {[string match "model name*" $line]} {
                return [string trim [string range $line [string first : $line]+1 end]]
            }
        }
    }
    return [exec uname -m]
}

proc loadavg {} {
    if {[catch {readfile /proc/loadavg} data]} {return unknown}
    return [join [lmap x [lrange $data 0 2] {format %.1f $x}] " "]
}

proc load1 {} {
    return [lindex [readfile /proc/loadavg] 0]
}

# The set of cpufreq governors of the CPUs, or "unknown".
proc governors {} {
    set found {}
    foreach p [glob -nocomplain /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor] {
        catch {lappend found [string trim [readfile $p]]}
    }
    set found [lsort -unique $found]
    if {![llength $found]} {return unknown}
    return [join $found ,]
}

# {pid {ticks uid comm}} for each process.
proc cpu_times {} {
    set out {}
    foreach p [glob -nocomplain -directory /proc -types d {[0-9]*}] {
        if {[catch {
            set st [readfile $p/stat]
            file stat $p info
        }]} continue
        set comm [string range $st [expr {[string first ( $st] + 1}] [expr {[string last ) $st] - 1}]]
        set rest [lrange [string range $st [expr {[string last ) $st] + 2}] end] 0 end]
        dict set out [file tail $p] [list [expr {[lindex $rest 11] + [lindex $rest 12]}] $info(uid) $comm]
    }
    return $out
}

# The processes other than this one that used more than MAX_PROC_CPU of
# one CPU over a sample of SECONDS, as a list of {share pid uid comm}.
proc busy_processes {{seconds 2.0}} {
    global MAX_PROC_CPU
    if {![file isdirectory /proc]} {return {}}
    set hz [exec getconf CLK_TCK]
    set a [cpu_times]
    exec sleep $seconds
    set b [cpu_times]
    set me [pid]
    set busy {}
    dict for {p v} $b {
        if {$p == $me || ![dict exists $a $p]} continue
        lassign $v ticks uid comm
        set share [expr {($ticks - [lindex [dict get $a $p] 0]) / double($hz) / $seconds}]
        if {$share > $MAX_PROC_CPU} {lappend busy [list $share $p $uid $comm]}
    }
    return [lsort -decreasing -real -index 0 $busy]
}

# The reasons that the machine is not quiet.
proc quiet_problems {} {
    global MAX_LOAD
    set problems {}
    set l [load1]
    if {$l > $MAX_LOAD} {
        lappend problems [format "the 1-minute load average is %.2f, over %.1f" $l $MAX_LOAD]
    }
    foreach b [busy_processes] {
        lassign $b share p uid comm
        lappend problems [format "process %d (%s, uid %d) uses %.0f %% of a CPU" $p $comm $uid [expr {$share * 100}]]
    }
    return $problems
}

# Stops the run when the machine is not quiet, unless FORCE. It checks
# again each 15 seconds for at most WAIT seconds, so that the load of the
# input files and of the builds can fall.
proc preflight {force wait} {
    set end [expr {[clock seconds] + $wait}]
    while 1 {
        set problems [quiet_problems]
        if {![llength $problems] || $force || [clock seconds] >= $end} break
        puts "pre-flight: [lindex $problems 0]; checking again in 15 s"
        exec sleep 15
    }
    set gov [governors]
    if {$gov ni {performance unknown}} {
        puts "note: the CPU governor is $gov; 'performance' gives steadier times"
    }
    foreach p $problems {puts "pre-flight: $p"}
    if {[llength $problems] && !$force} {
        die "pre-flight: the machine is not quiet. Stop the processes above, or give --force."
    }
    return $problems
}

# The TCLLIBPATH for a folder of Tcl packages: the folder and each folder
# in it, so that a package with no pkgIndex.tcl at its top, such as the
# modules of tcllib, is found.
proc tcl_deps_path {folder} {
    set folder [file normalize $folder]
    set dirs [list $folder]
    foreach d [lsort [glob -nocomplain -directory $folder -types d *]] {lappend dirs $d}
    return [list {*}$dirs]
}

# The versions of the packages of TCL_DEPS that tclsh loads, as a list of
# {task package version error}. The caller sets TCLLIBPATH in ::env.
proc tcl_package_versions {tclsh} {
    global TCL_DEPS
    set out {}
    foreach task [lsort [dict keys $TCL_DEPS]] {
        set pkg [lindex [dict get $TCL_DEPS $task] 0]
        set rc [catch {exec $tclsh << "if {\[catch {package require $pkg} v\]} {puts \"\$v\"; exit 1}; puts \$v" 2>@1} res]
        set v [expr {!$rc && [string trim $res] ne "" ? [string trim $res] : ""}]
        lappend out [list $task $pkg $v [lindex [split $res \n] 0]]
    }
    return $out
}

# The numbers in a string, as a list.
proc numbers {s} {
    return [lmap n [regexp -all -inline {[0-9]+} $s] {scan $n %d}]
}

proc cmpnums {a b} {
    foreach x [lindex $a 0] y [lindex $b 0] {
        if {$x eq ""} {return -1}
        if {$y eq ""} {return 1}
        if {$x < $y} {return -1}
        if {$x > $y} {return 1}
    }
    return 0
}

# A word is NAME=PATH or PATH. Splits it into {name path}.
proc split_named {w} {
    set i [string last = $w]
    if {$i >= 0 && ![file exists $w]} {
        return [list [string range $w 0 [expr {$i - 1}]] [string range $w [expr {$i + 1}] end]]
    }
    return [list "" $w]
}

# The tclsh of each --tclsh word, as a list of {language path patchlevel},
# the oldest first.
proc tclsh_list {words} {
    set out {}
    foreach w $words {
        lassign [split_named $w] name path
        if {[catch {exec $path << {puts [info patchlevel]} 2>@1} level] || [string trim $level] eq ""} {
            die "$path gives no version: [string range $level 0 199]"
        }
        set level [string trim $level]
        if {$name eq ""} {set name [join [lrange [split $level .] 0 1] .]}
        lappend out [list [numbers $level] tclsh$name $path $level]
    }
    set names [lmap t $out {lindex $t 1}]
    if {[llength [lsort -unique $names]] != [llength $names]} {
        die "two --tclsh have the same name: [join $names {, }]"
    }
    return [lmap t [lsort -command cmpnums $out] {lrange $t 1 3}]
}

proc stale {binary src} {
    expr {![file exists $binary] || [file mtime $binary] < [file mtime $src]}
}

# Builds the Go and Zig programs. Gives the folder of the binaries.
proc build {} {
    global here work TOOL
    set out [file join $work bin]
    file mkdir $out
    set ::env(GOFLAGS) -trimpath
    foreach src [lsort [glob -tails -directory [file join $here go] *.go]] {
        set bin [file join $out go-[file rootname $src]]
        if {[stale $bin [file join $here go $src]]} {
            set old [pwd]
            cd [file join $here go]
            set rc [catch {exec nice -n 19 $TOOL(go) build -o $bin $src 2>@stderr} msg]
            cd $old
            if {$rc} {die "go build $src failed: $msg"}
        }
    }
    unset ::env(GOFLAGS)
    set zsrc [lsort [glob -directory [file join $here zig] *.zig]]
    lappend zsrc [file join $here load load.zig]
    foreach src $zsrc {
        set bin [file join $out zig-[file rootname [file tail $src]]]
        if {[stale $bin $src]} {
            if {[catch {exec nice -n 19 $TOOL(zig) build-exe -OReleaseFast -femit-bin=$bin $src 2>@stderr} msg]} {
                die "zig build-exe $src failed: $msg"
            }
        }
    }
    return $out
}

proc script {lang task} {
    global here
    if {[string match ztcl* $lang]} {
        set p [file join $here ztcl $task.tcl]
        if {[file exists $p]} {return $p}
    }
    return [file join $here tcl $task.tcl]
}

# The command of one run, or "" when the language has no program for the
# task.
proc command {lang task arg bindir} {
    global TOOL MISSING ZTCL_ALLOW ZTCL_ALLOW_NET here
    if {[dict exists $MISSING [list $task $lang]]} {return ""}
    set allow [expr {$task in {http tls} ? $ZTCL_ALLOW_NET : $ZTCL_ALLOW}]
    switch -glob -- $lang {
        ztcl {return [list $TOOL(ztcl) --allow $allow --tclsh [script $lang $task] {*}$arg]}
        ztcl-nojit {return [list $TOOL(ztcl) --no-jit --allow $allow --tclsh [script $lang $task] {*}$arg]}
        tclsh* {return [list $TOOL($lang) [script $lang $task] {*}$arg]}
        python {return [list $TOOL(python) -I [file join $here py $task.py] {*}$arg]}
        go - zig {return [list [file join $bindir $lang-$task] {*}$arg]}
    }
    error "unknown language $lang"
}

proc free_port {} {
    set s [socket -server {} -myaddr 127.0.0.1 0]
    set port [lindex [chan configure $s -sockname] 2]
    close $s
    return $port
}

# Sets TCLLIBPATH, and anything in EXTRA (a dict), in the environment of
# the next programs. LANGENV is the dict of TCLLIBPATH values by language.
proc set_env {lang extra} {
    global LANGENV
    unset -nocomplain ::env(TCLLIBPATH) ::env(GOMAXPROCS)
    if {[dict exists $LANGENV $lang]} {set ::env(TCLLIBPATH) [dict get $LANGENV $lang]}
    dict for {k v} $extra {set ::env($k) $v}
}

# Starts a server and waits for its line "ready". Gives the channel.
proc start_server {cmd prefix} {
    set ch [open "|[list {*}$prefix {*}$cmd]" r]
    if {[catch {gets $ch line}] || [string trim $line] ne "ready"} {
        catch {exec kill [pid $ch]}
        catch {close $ch}
        die "server did not start: $cmd"
    }
    return $ch
}

proc stop_server {ch} {
    catch {exec kill [pid $ch]}
    catch {close $ch}
}

# Runs one program once. Gives the measured value, or "".
proc run_once {lang task arg bindir outpath tls_ctx} {
    global PIN AUX
    if {$task eq "http"} {
        set port [free_port]
        set cmd [command $lang $task [list $port] $bindir]
        if {$cmd eq ""} {return ""}
        set_env $lang [expr {$lang eq "go" ? {GOMAXPROCS 1} : {}}]
        set srv [start_server $cmd $PIN]
        if {[catch {exec {*}$AUX [file join $bindir zig-load] $port [lindex $arg 0]} res]} {
            stop_server $srv
            die "the load client failed: $res"
        }
        stop_server $srv
        set f [open $outpath w]
        puts $f ok
        close $f
        return [string trim $res]
    }
    if {$task eq "tls"} {
        set arg [concat [dict get $tls_ctx port] [dict get $tls_ctx ca] $arg]
    }
    set cmd [command $lang $task $arg $bindir]
    if {$cmd eq ""} {return ""}
    set_env $lang {}
    set errpath $outpath.err
    set t0 [clock microseconds]
    set rc [catch {exec {*}$PIN {*}$cmd > $outpath 2> $errpath < /dev/null} msg opts]
    set t1 [clock microseconds]
    if {$rc} {
        die "$lang $task failed: [string range [readfile $errpath] 0 599] $msg"
    }
    file delete $errpath
    return [expr {($t1 - $t0) / 1000.0}]
}

proc check_outputs {task outs} {
    set ds {}
    dict for {lang p} $outs {dict set ds $lang [fetch::sha256 $p]}
    if {[llength [lsort -unique [dict values $ds]]] > 1} {
        set lines {}
        dict for {lang p} $outs {
            set f [open $p rb]
            set head [read $f 160]
            close $f
            lappend lines [format "  %-11s %s %s" $lang [string range [dict get $ds $lang] 0 11] [list $head]]
        }
        die "different output for $task:\n[join $lines \n]"
    }
}

# The first and third quartiles, as the "inclusive" method of Python.
proc quartiles {xs} {
    set v [lsort -real $xs]
    set n [llength $v]
    if {$n < 4} {return [list [lindex $v 0] [lindex $v end]]}
    set m [expr {$n - 1}]
    set out {}
    foreach i {1 3} {
        set j [expr {$i * $m / 4}]
        set delta [expr {$i * $m - $j * 4}]
        lappend out [expr {([lindex $v $j] * (4 - $delta) + [lindex $v $j+1] * $delta) / 4.0}]
    }
    return $out
}

proc median {xs} {
    set v [lsort -real $xs]
    set n [llength $v]
    if {$n % 2} {return [lindex $v [expr {$n / 2}]]}
    return [expr {([lindex $v [expr {$n / 2 - 1}]] + [lindex $v [expr {$n / 2}]]) / 2.0}]
}

# The interquartile range of XS as a share of its median.
proc spread {xs} {
    lassign [quartiles $xs] q1 q3
    set m [median $xs]
    return [expr {$m ? ($q3 - $q1) / $m : 0.0}]
}

proc min_of {xs} {lindex [lsort -real $xs] 0}
proc max_of {xs} {lindex [lsort -real $xs] end}

proc main {} {
    global argv here root work LANGS TASKS MISSING TCL_DEPS PIN AUX TOOL LANGENV
    set check 0
    set only ""
    set langspec [join $LANGS ,]
    set min_rounds 5
    set max_rounds 15
    set warmup 1
    set target 0.05
    set force 0
    set wait_quiet 300
    set taskset ""
    set taskset_aux ""
    set ztcl [file join $root zig-out bin ztcl]
    set tclsh_words {}
    set python python3
    set go go
    set zig zig
    set deps_words {}
    set tcllib ""
    set outfile [file join $here results.tsv]
    set args $argv
    while {[llength $args]} {
        set a [lindex $args 0]
        set args [lrange $args 1 end]
        switch -- $a {
            --check {set check 1}
            --force {set force 1}
            --only - --langs - --min-rounds - --max-rounds - --rounds - --warmup - --target - --wait-quiet -
            --taskset - --taskset-aux - --ztcl - --tclsh - --python - --go - --zig - --tcl-deps - --tcllib - --out {
                if {![llength $args]} {die "$a needs a value"}
                set v [lindex $args 0]
                set args [lrange $args 1 end]
                switch -- $a {
                    --only {set only $v}
                    --langs {set langspec $v}
                    --min-rounds {set min_rounds $v}
                    --max-rounds {set max_rounds $v}
                    --rounds {set min_rounds $v; set max_rounds $v}
                    --warmup {set warmup $v}
                    --target {set target $v}
                    --wait-quiet {set wait_quiet $v}
                    --taskset {set taskset $v}
                    --taskset-aux {set taskset_aux $v}
                    --ztcl {set ztcl $v}
                    --tclsh {lappend tclsh_words $v}
                    --python {set python $v}
                    --go {set go $v}
                    --zig {set zig $v}
                    --tcl-deps {lappend deps_words $v}
                    --tcllib {set tcllib $v}
                    --out {set outfile $v}
                }
            }
            default {die "unknown argument $a"}
        }
    }
    set TOOL(ztcl) $ztcl
    set TOOL(python) $python
    set TOOL(go) $go
    set TOOL(zig) $zig
    set want [split $langspec ,]
    set tclshs {}
    if {"tclsh" in $want} {
        if {![llength $tclsh_words]} {set tclsh_words [list [expr {[auto_execok tclsh] ne "" ? [lindex [auto_execok tclsh] 0] : "tclsh"}]]}
        set tclshs [tclsh_list $tclsh_words]
    }
    foreach t $tclshs {set TOOL([lindex $t 0]) [lindex $t 1]}
    set langs {}
    foreach l $want {
        if {$l eq "tclsh"} {
            foreach t $tclshs {lappend langs [lindex $t 0]}
        } else {
            lappend langs $l
        }
    }
    set tasks [expr {$only ne "" ? [split $only ,] : [dict keys $TASKS]}]
    set scale [expr {$check ? 0.01 : 1.0}]
    if {$taskset ne ""} {set PIN [concat taskset -c $taskset $PIN]}
    if {$taskset_aux ne ""} {set AUX [concat taskset -c $taskset_aux $AUX]}

    set data [file join $work data-[format %g $scale]]
    if {![file exists [file join $data done]]} {
        file mkdir $work
        exec nice -n 19 $ztcl --allow file,channels --tclsh [file join $here gen.tcl] $data $scale 2>@stderr
        close [open [file join $data done] w]
    }
    set bindir [build]
    # After the input files and the builds, so that their load is not in the rounds.
    set problems [expr {$check ? {} : [preflight $force $wait_quiet]}]
    unset -nocomplain ::env(TCLLIBPATH)
    # The folder of packages of each tclsh: NAME=DIR for the tclsh of that
    # name, and a DIR with no name for each other tclsh.
    set deps {}
    foreach w $deps_words {
        lassign [split_named $w] name folder
        if {$name ne "" && ![info exists TOOL(tclsh$name)]} {
            die "--tcl-deps $w: no --tclsh has the name $name"
        }
        dict set deps [expr {$name ne "" ? "tclsh$name" : ""}] [tcl_deps_path $folder]
    }
    set LANGENV {}
    set tclsh_lines {}
    foreach t $tclshs {
        lassign $t lang path level
        set lp ""
        if {[dict exists $deps $lang]} {
            set lp [dict get $deps $lang]
        } elseif {[dict exists $deps ""]} {
            set lp [dict get $deps ""]
        } elseif {$tcllib ne ""} {
            set lp $tcllib
        }
        if {$lp ne ""} {dict set LANGENV $lang $lp}
        set_env $lang {}
        set line $level
        foreach r [tcl_package_versions $path] {
            lassign $r task pkg v err
            if {$v eq ""} {
                dict set MISSING [list $task $lang] [lindex [dict get $TCL_DEPS $task] 1]
                if {$lp ne ""} {
                    die "$path cannot load the package $pkg from $lp: $err"
                }
            } else {
                append line ", $pkg $v"
            }
        }
        lappend tclsh_lines "$lang\t$line"
    }
    set outdir [file join $work out]
    file mkdir $outdir

    set tls_ctx {}
    set tls_srv ""
    if {"tls" in $tasks} {
        set tls_ctx [dict create port [free_port] ca [file join $work ca.pem]]
        set_env none {}
        set tls_srv [start_server [list [file join $bindir go-tlsserver] [dict get $tls_ctx port] $work] $AUX]
    }

    set env_lines [list \
        "date\t[clock format [clock seconds] -format {%Y-%m-%d %H:%M %Z}]" \
        "cpu\t[cpu_model], [exec nproc --all] logical CPUs" \
        "nproc\t[exec nproc]" \
        "os\t[exec uname -s] [exec uname -r]" \
        "kernel\t[exec uname -r] [exec uname -v]" \
        "governor\t[governors]" \
        "load_start\t[loadavg]" \
        "preflight\t[expr {[llength $problems] ? [join $problems {; }] : {quiet}}]" \
        "ztcl\t[string trim [exec $ztcl --allow channels --tclsh << {puts [info patchlevel]}]], commit [exec git -C $root rev-parse --short HEAD]"]
    lappend env_lines {*}$tclsh_lines
    if {[llength $tclshs]} {lappend env_lines "baseline\t[lindex $tclshs end 0]"}
    lappend env_lines \
        "python\t[version [list $python -V]]" \
        "go\t[version [list $go version]]" \
        "zig\t[version [list $zig version]]" \
        "nice\t10 for each run, 19 for the builds" \
        "taskset\tprograms on CPU [expr {$taskset ne {} ? $taskset : {any}}], helpers on CPU [expr {$taskset_aux ne {} ? $taskset_aux : {any}}]" \
        "warmup\t[expr {$check ? 0 : $warmup}] rounds, not kept"

    set keys {}
    foreach t $tasks {
        foreach l $langs {
            if {[command $l $t {} $bindir] ne ""} {
                lappend keys [list $t $l]
                set samples($t,$l) {}
            }
        }
    }
    rng::seed 7
    set warm [expr {$check ? 0 : $warmup}]
    set rounds [expr {$check ? 1 : $max_rounds}]
    if {[catch {
        for {set rnd -$warm} {$rnd < $rounds} {incr rnd} {
            # A new order of the programs in each round.
            set order $keys
            for {set i [expr {[llength $order] - 1}]} {$i > 0} {incr i -1} {
                set j [expr {[rng::next] % ($i + 1)}]
                set tmp [lindex $order $j]
                lset order $j [lindex $order $i]
                lset order $i $tmp
            }
            set outs {}
            foreach pair $order {
                lassign $pair task lang
                set arg [lindex [dict get $TASKS $task] [expr {$check ? 3 : 2}]]
                set arg [expr {$arg eq "-" ? ($task eq "hello" ? {} : [list $data]) : [list $arg]}]
                set outpath [file join $outdir $task.$lang.out]
                set v [run_once $lang $task $arg $bindir $outpath $tls_ctx]
                if {$rnd >= 0} {lappend samples($task,$lang) $v}
                dict set outs $task $lang $outpath
            }
            if {$rnd == -$warm} {
                dict for {task o} $outs {check_outputs $task $o}
                puts "round [expr {$warm == 0 ? "1" : "warm-up 1"}]: the outputs agree for each task"
            }
            if {$rnd < 0} {
                puts "warm-up round [expr {$rnd + $warm + 1}], load [loadavg]"
                continue
            }
            lappend env_lines "load_round_[expr {$rnd + 1}]\t[loadavg]"
            if {$rnd + 1 >= $min_rounds} {
                set worst 0
                foreach k $keys {set worst [expr {max($worst, [spread $samples([lindex $k 0],[lindex $k 1])])}]}
                puts [format "round %d: largest IQR / median %.1f %%, load %s" [expr {$rnd + 1}] [expr {$worst * 100}] [loadavg]]
                if {$worst <= $target} break
            } else {
                puts "round [expr {$rnd + 1}], load [loadavg]"
            }
        }
    } err opts]} {
        if {$tls_srv ne ""} {stop_server $tls_srv}
        return -options $opts $err
    }
    if {$tls_srv ne ""} {stop_server $tls_srv}
    if {$check} {
        foreach k [lsort $keys] {
            lassign $k task lang
            puts [format "%-9s %-11s %10.1f %s" $task $lang [lindex $samples($task,$lang) 0] [lindex [dict get $TASKS $task] 1]]
        }
        return
    }
    lappend env_lines "load_end\t[loadavg]"
    # The geometric means against the baseline tclsh: one over the
    # programs of Are We Fast Yet, the headline of #2469, and one over
    # the other tasks with times, so the micro tasks do not weigh in the
    # first.
    set means {}
    if {[llength $tclshs]} {
        set base tclsh[lindex $tclshs end 0]
        foreach lang [lsort -unique [lmap k $keys {lindex $k 1}]] {
            if {$lang eq $base} continue
            foreach group {awfy other} {
                set sum 0.0
                set n 0
                foreach k $keys {
                    lassign $k task l
                    if {$l ne $lang || [lindex [dict get $TASKS $task] 1] ne "ms"} continue
                    if {[string match awfy_* $task] != ($group eq "awfy")} continue
                    if {![info exists samples($task,$base)]} continue
                    set sum [expr {$sum + log([median $samples($task,$lang)] / [median $samples($task,$base)])}]
                    incr n
                }
                if {$n > 0} {lappend means "geomean_$group\t$lang\t[format %.3f [expr {exp($sum / $n)}]]\t$n tasks, time against $base"}
            }
        }
    }
    lappend env_lines {*}$means
    set f [open $outfile w]
    puts $f "# The results of bench/compare/run.tcl. One row for each task and language."
    foreach line $env_lines {puts $f "# $line"}
    dict for {k why} $MISSING {puts $f "# missing\t[lindex $k 0]\t[lindex $k 1]\t$why"}
    puts $f "task\tfamily\tlang\tunit\tmedian\tq1\tq3\tmin\tmax\truns"
    foreach k $keys {
        lassign $k task lang
        set xs $samples($task,$lang)
        lassign [quartiles $xs] q1 q3
        puts $f [format "%s\t%s\t%s\t%s\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%d" $task [lindex [dict get $TASKS $task] 0] $lang \
            [lindex [dict get $TASKS $task] 1] [median $xs] $q1 $q3 [min_of $xs] [max_of $xs] [llength $xs]]
    }
    close $f
    puts [format "%-9s %-11s %12s %7s %12s %12s %4s" task lang median "IQR %" min max runs]
    foreach k $keys {
        lassign $k task lang
        set xs $samples($task,$lang)
        puts [format "%-9s %-11s %12.1f %7.1f %12.1f %12.1f %4d" $task $lang [median $xs] [expr {[spread $xs] * 100}] [min_of $xs] [max_of $xs] [llength $xs]]
    }
    foreach line $means {puts [string map {\t " "} $line]}
    puts $outfile
}

main
