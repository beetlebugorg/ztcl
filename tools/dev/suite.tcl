# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev suite: runs the test files of the Tcl source on ztcl and prints
# the counts, and writes the pages of the results (suite/pages.tcl).
#
#   ./dev suite run                         the 37 core files of core-9-1-0
#   ./dev suite run -all -j 0               all files, one run per core
#   ./dev suite run -jit string.test        one file, with the JIT at 0
#   ./dev suite run -tag core-8-6-16 -all   the suite of Tcl 8.6
#   ./dev suite compare -jit NONE.tsv JIT.tsv  the tests that differ with the JIT
#
# The output has one line for each file (the counts of the tests that
# pass, fail, and are skipped) in the order of the files, then the
# totals. The counts do not change with -j.
#
# How a file runs:
#
# 1. The file gets a root folder with a copy of the support scripts and
#    a `ztclsh`: the `tclsh` of the tests, which is the `ztcl` program with the
#    options of the run.
# 2. The run is a pipeline with a time limit of 1200 s, a compute limit,
#    and a memory limit of 2 GiB, so a test that loops or allocates
#    without end stops.
# 3. Up to -j pipelines run at one time, and the event loop collects
#    their output. The files of SERIAL run one at a time after the
#    others: they need the time of the machine or fixed ports.
# 4. A file of FLAKY that fails runs one more time, and the run with
#    more passes counts.
# 5. httpPipeline.test runs in parts, all at one time and with nothing
#    beside them: its tests wait most of the time. A local server answers
#    them (`startServer`), and a run takes a sample of the tests, as all
#    of them take minutes (-pipeline 1).

dev::command suite "Run the Tcl test suite on ztcl and print the counts."

namespace eval dev::suite {
    # The files of a run with no file and no -all.
    variable core {
        set.test incr.test if.test while.test for.test foreach.test
        proc.test uplevel.test upvar.test expr.test list.test lindex.test
        llength.test lrange.test linsert.test lreplace.test lsearch.test
        join.test split.test concat.test append.test string.test
        format.test switch.test eval.test parse.test lmap.test apply.test
        rename.test error.test lset.test namespace.test regexp.test
        binary.test info.test dict.test scan.test
    }
    # The files that need the time of the machine or fixed ports.
    variable serial {
        socket.test http.test http11.test httpold.test event.test
        chanio.test io.test timer.test
    }
    # The tests that fail under load: a file, and a test name or "*" for
    # any test. A name needs the records of -records. cmdMZ-6.13 has a
    # time limit of 500 ms, and a Debug build fails it in 3 of 110 runs
    # under load (ztcl#2599).
    variable flaky {chanio.test chan-io-36.1 cmdMZ.test cmdMZ-6.13}
    # For `./dev suite compare`: the counts of socket.test move between
    # two runs in one mode, so it is not compared. The tests of the loose
    # files depend on the speed of the machine: they are not compared one
    # by one, and the count of their passes may differ by `slack`.
    variable uncompared {socket.test}
    variable loose {io.test chanio.test}
    variable slack 2

    # The capabilities, the limits, and the programs of `exec` of a run.
    variable caps package,interp,clock,channels,file,event,socket,exec,thread,sqlite
    variable limits {--compute 1000000000 --mem 2147483648 --threads 16}
    variable programs cat,echo,sh,/bin/sh,sleep,ls,grep,fgrep,wc,id,groups,whoami,ps,kill,mknod,true,false
    variable timeLimit 1200

    # The file that runs in parts, and the count of its parts: 64 for all
    # tests, and 16 for a sample. The start of 64 programs at one time takes
    # seconds, and a test whose first request is late then fails.
    variable partsFile httpPipeline.test
    variable parts 64
}

# The pages of the results (docs/dev/suite.md and docs/compatibility.md).
foreach f {pages combine page compat chart table} {
    source [file join [file dirname [info script]] suite $f.tcl]
}

# ---- One run ----------------------------------------------------------

# The test files that a test file sources: macOSXLoad.test runs
# load.test and unload.test again with the extension .bundle.
variable dev::suite::companions {macOSXLoad.test {load.test unload.test}}

# The program and the options that stop a run after timeLimit seconds:
# timeout(1), or perl, which stops the process group with status 124.
# timeout goes by its full path: the run has PATH=/usr/bin:/bin, and on
# macOS timeout comes from Homebrew, in /opt/homebrew/bin.
proc dev::suite::timeLimit {} {
    variable timeLimit
    # On Windows the full path names timeout.exe of the system, a
    # program of another kind: the run finds timeout(1) of Git for
    # Windows in its /usr/bin.
    if {$::tcl_platform(platform) eq "windows"} {return [list timeout $timeLimit]}
    set t [auto_execok timeout]
    if {$t ne ""} {return [list {*}$t $timeLimit]}
    list perl -e {$s = shift; $p = fork(); if (!$p) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127 }
        $SIG{ALRM} = sub { kill "KILL", -$p; waitpid($p, 0); exit 124 }; alarm $s; waitpid($p, 0);
        exit($? >> 8)} $timeLimit
}

# The options of the `ztcl` program for the tests of one root folder.
proc dev::suite::runnerOptions {cfg root} {
    variable caps
    variable limits
    variable programs
    set allow $programs
    # winPipe.test runs $env(COMSPEC), the shell of Windows, as the other
    # files run sh.
    if {$::tcl_platform(platform) eq "windows" && [info exists ::env(COMSPEC)]} {
        append allow , $::env(COMSPEC)
    }
    # exec.test runs chcp and attrib of the system folder of Windows
    # (exec-win-6.3, 7.1, 7.3).
    if {$::tcl_platform(platform) eq "windows"} {append allow ,chcp,attrib}
    concat [dict get $cfg opts] $limits [list --allow $caps --root $root \
        --exec-timeout 120000 --exec-allow $allow --exec-allow-root /ztclsh,/tcltest \
        --exe-name /ztclsh --library /usr/lib/tcl8.6]
}

# Starts the HTTP server of tools/suite/httpserver.tcl on 127.0.0.1, one
# time for a run, and gives its port. The server ends with the run.
proc dev::suite::startServer {cfg} {
    variable server
    if {![info exists server]} {
        set ch [open |[list [dict get $cfg runner] --allow socket,channels,event,clock --tclsh [dev::path tools suite httpserver.tcl]] r+]
        if {[gets $ch line] < 0 || ![regexp {^port (\d+)$} $line - port]} {dev::fail "the HTTP server of the suite did not start"}
        set server [list $ch $port]
    }
    lindex $server 1
}

# Changes the copy of httpPipeline.test in DIR for part PART of its run:
# the pages come from the local server, and the part runs its own tests
# of the sample. Gives the script that turns the constraints on.
proc dev::suite::pipelinePart {cfg dir root part} {
    variable partsFile
    variable parts
    set path [file join $dir $partsFile]
    set text [dev::read $path]
    set host http://test-tcl-http.kerlin.org/
    # Tcl 9.1 has tabs there, and Tcl 8.6 spaces.
    set call {^\s+test httpPipeline-}
    if {[string first $host $text] < 0 || ![regexp -line $call $text]} {dev::fail "$partsFile has another form: see pipelinePart in tools/dev/suite.tcl"}
    regsub -line $call $text {tt_part httpPipeline-} text
    dev::write $path [string map [list $host http://127.0.0.1:[startServer $cfg]/] $text]
    set each [dict get $cfg pipeline]
    dev::write $root.part.tcl [string map [list EACH $each PARTS $parts PART $part] {
        foreach c {serverNeeded timeout1s duplicate} {set ::tt_cons($c) 1}
        set tt_seq -1
        proc tt_part {name args} {
            global tt_seq
            incr tt_seq
            if {$tt_seq % EACH == 0 && $tt_seq / EACH % PARTS == PART} {uplevel 1 [list test $name {*}$args]}
        }
    }]
    return $root.part.tcl
}

# Makes the root folder of one test file, and gives the command of its
# run. PART is the number of the part of a file that runs in parts.
proc dev::suite::prepare {cfg file {part ""}} {
    set tests [dict get $cfg tests]
    set runner [dict get $cfg runner]
    set root [file join [dict get $cfg tmp] [incr ::dev::suite::seq]]
    file mkdir $root
    # The test file and its support scripts are in the folder /tests of
    # the root, the start folder of the run, as the folder tests of Tcl
    # is not the root of its machine: safe.test maps the folder of the
    # tests to a name in its paths.
    set dir [file join $root tests]
    file mkdir $dir
    foreach s [glob -nocomplain -directory $tests *.tcl httpd] {file copy $s $dir}
    file copy [file join $tests $file] $dir
    # A file that sources other test files gets them too.
    variable companions
    if {[dict exists $companions $file]} {
        foreach f [dict get $companions $file] {
            if {[file exists [file join $tests $f]]} {file copy [file join $tests $f] $dir}
        }
    }
    # The zip files of zipfs.test, in the folder zipfiles next to it.
    if {$file eq "zipfs.test" && [file isdirectory [file join $tests zipfiles]]} {
        file copy [file join $tests zipfiles] $dir
    }
    # The packages, modules, and tclIndex files of safe.test, in the
    # folder auto0 next to it.
    if {$file eq "safe.test" && [file isdirectory [file join $tests auto0]]} {
        file copy [file join $tests auto0] $dir
    }
    # The encoding files of Tcl, for a file that uses an encoding.
    set enc [file join $tests .. library encoding]
    # zipfs.test makes a zip of the folder encoding, and mounts it.
    if {[file isdirectory $enc] && ($file eq "zipfs.test" ||
        [regexp {encoding (convert|system|names)|-encoding [a-z]} [dev::read [file join $tests $file]]])} {
        file mkdir [file join $root usr lib tcl8.6]
        file copy $enc [file join $root usr lib tcl8.6]
    }
    # The real tcltest package, for a file that tests it in a child
    # interpreter (tcltest.test), or that runs a child process that
    # loads it (winDde.test).
    set pkg [file join $tests .. library tcltest]
    if {[file isdirectory $pkg] && [file tail $file] in {tcltest.test winDde.test}} {
        file mkdir [file join $root usr lib tcl8.6]
        file copy $pkg [file join $root usr lib tcl8.6]
    }
    set options [runnerOptions $cfg $root]
    # ZTCL_SUITE_HOST=1: the run uses the real paths of the host in place
    # of a root folder, as tclsh does (the host mode of fsroot). It is for
    # the tests of links and of two devices, which the root does not allow.
    set hostMode [info exists ::env(ZTCL_SUITE_HOST)]
    if {$hostMode} {
        set i [lsearch $options --root]
        set options [lreplace $options $i [expr {$i + 1}]]
        foreach {k v} [list --exe-name $root/ztclsh --library $root/usr/lib/tcl8.6 --exec-allow-root $root/ztclsh,$root/tcltest] {
            set i [lsearch $options $k]
            set options [lreplace $options [expr {$i + 1}] [expr {$i + 1}] $v]
        }
        dev::write $root.host.tcl "set tt_interpreter $root/ztclsh\n"
    }
    # A file of Windows only runs with the platform constraints of
    # Windows on a Windows host (tt_platform of tools/suite/tcltest.tcl).
    # Each file has the path rules of Windows in its root on Windows,
    # the rules that a script gets there (#2612).
    set winFile [expr {$::tcl_platform(platform) eq "windows" &&
        ([string match win*.test $file] || $file eq "registry.test")}]
    if {$winFile && $file eq "registry.test"} {
        # registry.test reaches the key HKEY_CURRENT_USER\TclFoobar of
        # the user, and makes and deletes it, as in Tcl: the run has that
        # key only.
        lappend options --allow registry --registry-allow HKEY_CURRENT_USER\\TclFoobar
    }
    if {$winFile && $file eq "winDde.test"} {
        # winDde.test makes DDE servers in this process and in child
        # processes, and calls them through the service TclEval only.
        lappend options --allow dde --dde-allow TclEval
    }
    # `ztclsh` is the `ztcl` program, with its options in the file
    # ROOT.args, one word on each line (suiteArgs of src/cli/main.zig).
    # Windows runs no shell script as a program, and a shell changes the
    # environment of the tests: dash drops the variable `§` of env-4.3,
    # and bash writes a warning for the locale `japanese` of
    # unixInit-3.2. So it is a copy: a link gives the path of its target
    # to the program.
    if {$::tcl_platform(platform) eq "windows"} {file mkdir $root.tmp}
    # A part of httpPipeline.test starts no program, and 64 copies of a
    # Debug build take 12 GB.
    if {$part eq ""} {file copy $runner [file join $root ztclsh]}
    dev::write $root.args [join [concat $options --tclsh] \n]\n
    # main.test tests Tcl_Main of the C API, with the test program of
    # Tcl: the suite runner of a build with the C API, by the name
    # `tcltest` (suite_cmds.zig).
    if {[file tail $file] eq "main.test" && "9.1" in [dict get $cfg opts]} {
        file copy $runner [file join $root tcltest]
        dev::write $root.main.tcl "set tt_interpreter /tcltest\n"
    }
    # The run has no data of the caller: its environment is this list,
    # the array `env` of the tests, and each program of `exec` gets that
    # array as it is (env.test). The local zone is the zone of the tests
    # of clock.test. On Windows a program needs the folders of the
    # system, and MSYS2_ARG_CONV_EXCL keeps Git Bash from changing the
    # paths of the root.
    set env [list env -i PATH=/usr/bin:/bin HOME=$root LANG=C TZ=:America/Detroit]
    # main.test gives tclsh the arguments À and € in the system encoding,
    # so it needs a locale of UTF-8: with LANG=C the encoding is
    # iso8859-1, and Tcl 9.1 fails at €.
    if {[file tail $file] eq "main.test"} {lset env 4 LANG=C.UTF-8}
    # The name of the user, for tcl_platform(user) (safe-16.2).
    foreach name {USER LOGNAME USERNAME} {
        if {[info exists ::env($name)]} {lappend env $name=$::env($name)}
    }
    if {$::tcl_platform(platform) eq "windows"} {
        foreach name {SYSTEMROOT SYSTEMDRIVE WINDIR USERPROFILE COMSPEC PATHEXT} {
            if {[info exists ::env($name)]} {lappend env $name=$::env($name)}
        }
        lappend env TMP=$root.tmp TEMP=$root.tmp MSYS2_ARG_CONV_EXCL=/ztclsh\;/usr/lib/tcl8.6
    }
    set extra [dict get $cfg extra]
    # The helpers of the Tcl 9 tests (::tcltests::localIPv4Address).
    # Only a run of Tcl 9.1: the files of Tcl 8.6 have no such helpers, and the constraints of this file skip tests there.
    # The file calls testConstraint, so it goes after tcltest.tcl.
    set helpers {}
    if {"9.1" in [dict get $cfg opts] && [file exists [file join $dir tcltests.tcl]]} {
        # tcltest.test tests the package tcltest itself, and runs 108 tests
        # only with the helpers before tcltest.tcl, as before (42 after).
        if {$file eq "tcltest.test"} {lappend extra [file join $dir tcltests.tcl]} else {set helpers [list [file join $dir tcltests.tcl]]}
    }
    # ZTCL_SUITE_CONS="perf extensive": constraints that the run turns on,
    # as `-constraints` of tcltest does. They go after tcltest.tcl, which
    # sets the defaults, and before the file, which may set them again.
    # ZTCL_SUITE_SHIM=FILE: a script that the run loads after tcltest.tcl,
    # for a stand-in of a test command that ztcl does not have.
    if {[info exists ::env(ZTCL_SUITE_SHIM)]} {lappend helpers $::env(ZTCL_SUITE_SHIM)}
    if {[info exists ::env(ZTCL_SUITE_CONS)]} {
        dev::write $root.cons.tcl "foreach c [list $::env(ZTCL_SUITE_CONS)] {set ::tt_cons(\$c) 1}\n"
        lappend helpers $root.cons.tcl
    }
    if {$part ne ""} {lappend helpers [pipelinePart $cfg $dir $root $part]}
    if {[file exists $root.main.tcl]} {lappend extra $root.main.tcl}
    if {[file exists $root.host.tcl]} {lappend extra $root.host.tcl}
    if {$winFile} {
        # $env(TEMP) is the host path $root.tmp. With the path rules of
        # Windows a script reads it as a path of the root, below the
        # drive: that folder exists in the root too, so the tests of
        # winFCmd find TEMP there, and a program of exec has the real one.
        file mkdir [file join $root {*}[lrange [file split [file normalize $root.tmp]] 1 end]]
        set platform "set tt_platform windows\n"
        if {$file eq "registry.test"} {
            # registry-11.2 keeps its key.
            # Tcl 9.1 runs it with tcl::registry.
            append platform "set tt_after {foreach c {tcl::registry registry} {catch {\$c delete HKEY_CURRENT_USER\\\\TclFoobar}}}\n"
        }
        dev::write $root.platform.tcl $platform
        lappend extra $root.platform.tcl
    }
    set cmd [concat $env [timeLimit] [list $runner] $options --cwd $dir --tclsh-mode --keep-going --scripts $extra \
        [list [dev::path tools suite tcltest.tcl]] $helpers [list $file [dev::path tools suite tcltest-end.tcl]]]
    list $root $cmd
}

# The last line of counts of a run: "pass N fail N skip N", or "".
proc dev::suite::counts {raw} {
    set last ""
    foreach line [split $raw \n] {
        if {[regexp {^pass [0-9]+ fail} $line]} {set last $line}
    }
    return $last
}

# 1 if a run of a FLAKY file failed in one of its flaky tests.
proc dev::suite::flakyFail {file raw} {
    variable flaky
    foreach {f name} $flaky {
        if {$f ne $file} continue
        if {$name eq "*" && [lindex [counts $raw] 3] > 0} {return 1}
        if {[string first "tt\tfail\t$name\t" $raw] >= 0} {return 1}
    }
    return 0
}

# ---- The compare of two runs ----------------------------------------------

# The records of a run (-records) as a dict: {FILE NAME} -> kind.
proc dev::suite::readRecords {path} {
    set d [dict create]
    foreach line [split [dev::read $path] \n] {
        lassign [split $line \t] file kind name
        if {$name eq ""} continue
        dict set d [list $file $name] $kind
    }
    return $d
}

# 1 if FLAKY names the test NAME of FILE, or each test of FILE.
proc dev::suite::isFlaky {file name} {
    variable flaky
    foreach {f n} $flaky {
        if {$f eq $file && ($n eq "*" || $n eq $name)} {return 1}
    }
    return 0
}

# The tests whose kind differs between the dicts A and B (readRecords), as
# a sorted list of {FILE NAME KIND-A KIND-B}. A test that one run does not
# have has the kind "none": a file that stops early loses its tests. The
# tests of an uncompared file, of a loose file, and of FLAKY are left out.
proc dev::suite::differ {a b} {
    variable loose
    variable uncompared
    set out {}
    foreach k [lsort -unique [concat [dict keys $a] [dict keys $b]]] {
        lassign $k file name
        if {$file in $loose || $file in $uncompared || [isFlaky $file $name]} continue
        set ka [expr {[dict exists $a $k] ? [dict get $a $k] : "none"}]
        set kb [expr {[dict exists $b $k] ? [dict get $b $k] : "none"}]
        if {$ka ne $kb} {lappend out [list $file $name $ka $kb]}
    }
    return $out
}

# The loose files whose count of passes differs by more than SLACK
# between A and B, as {FILE PASSES-A PASSES-B}. A file in neither run is
# left out.
proc dev::suite::looseDiffer {a b} {
    variable loose
    variable slack
    set out {}
    foreach file $loose {
        set n {}
        foreach d [list $a $b] {
            set c 0
            dict for {k kind} $d {
                if {[lindex $k 0] eq $file && $kind eq "pass"} {incr c}
            }
            lappend n $c
        }
        lassign $n na nb
        if {$na + $nb == 0} continue
        if {abs($na - $nb) > $slack} {lappend out [list $file $na $nb]}
    }
    return $out
}

# The faults of the runs again of one file, alone: NONE and JIT are the
# records of the run with no JIT and of the run with MODE, and NAMES are
# the tests of the file that differed in the full runs. Each of them must
# be in the records of both runs: a run that broke has no records, and
# empty records would equal each other. Then each test that differs again
# is a fault. The result is a list of lines.
proc dev::suite::again {file names none jit mode} {
    set out {}
    foreach name $names {
        foreach {d m} [list $none "no JIT" $jit $mode] {
            if {![dict exists $d [list $file $name]]} {
                lappend out "FAULT $file $name: not in the records of the run alone with $m"
            }
        }
    }
    foreach d [differ $none $jit] {
        lassign $d f name ka kb
        if {$ka eq "none" || $kb eq "none"} {
            if {$name in $names} continue
        }
        lappend out "FAULT $f $name: $ka with no JIT, $kb with $mode, alone too"
    }
    return $out
}

# The faults of several runs again of one file, alone: RUNS holds the
# lines of `again` for each run. A line of a broken run (a test with no
# record, or with the kind "none") is a fault in any run: the JIT may
# have stopped the program. A test of two other kinds is a fault only
# when the same line, so the same two kinds, comes in each run: a test
# of time on a slow machine differs in one run and passes in the next.
# The result is {BROKEN STEADY}, two lists of lines.
proc dev::suite::steady {runs} {
    set broken {}
    set steady {}
    set k 0
    foreach lines $runs {
        set other {}
        foreach l $lines {
            if {[regexp {: (not in the records |none with |\S+ with no JIT, none with )} $l]} {
                if {$l ni $broken} {lappend broken $l}
            } else {
                lappend other $l
            }
        }
        if {$k} {
            set steady [lmap l $steady {expr {$l in $other ? $l : [continue]}}]
        } else {
            set steady $other
        }
        incr k
    }
    list $broken $steady
}

# The lines of RUNS (as for `steady`) that are no fault: each line that
# is missing from FAULTS, with the count of the runs where it came, as
# {LINE COUNT}, in the order of their first run.
proc dev::suite::seldom {runs faults} {
    set count [dict create]
    foreach lines $runs {
        foreach l [lsort -unique $lines] {
            if {$l ni $faults} {dict incr count $l}
        }
    }
    set out {}
    dict for {l n} $count {lappend out [list $l $n]}
    return $out
}

# ---- The scheduler -------------------------------------------------------
#
# The queue has one entry for each run: {file serial?}. `pump` starts
# runs until -j run, or until a serial run waits for the others to end.
# `collect` reads the output of a run, and `finish` keeps its result.

proc dev::suite::start {cfg file {part ""}} {
    variable running
    lassign [prepare $cfg $file $part] root cmd
    set here [pwd]
    cd [file join $root tests]
    set ch [open |[concat $cmd [list 2>@1]] r]
    cd $here
    fconfigure $ch -translation binary -blocking 0
    fileevent $ch readable [list dev::suite::collect $cfg $ch $file $root [clock milliseconds] ""]
    incr running
}

# Gives the owner each permission on each folder under DIR. A test that
# fails midway can leave a folder with no permission, and a delete stops
# there, as in tclsh.
proc dev::suite::clean {dir} {
    if {![file isdirectory $dir] || [file type $dir] eq "link"} return
    catch {file attributes $dir -permissions u+rwx}
    foreach f [glob -nocomplain -directory $dir -types {d hidden} *] {
        if {[file tail $f] ni {. ..}} {dev::suite::clean $f}
    }
    foreach f [glob -nocomplain -directory $dir -types d *] {dev::suite::clean $f}
}

proc dev::suite::collect {cfg ch file root t0 buf} {
    append buf [read $ch]
    if {![eof $ch]} {
        # The buffer goes into the next call of the handler.
        fileevent $ch readable [list dev::suite::collect $cfg $ch $file $root $t0 $buf]
        return
    }
    fconfigure $ch -blocking 1
    set rc 0
    if {[catch {close $ch} msg opts]} {
        set code [dict get $opts -errorcode]
        set rc [expr {[lindex $code 0] eq "CHILDSTATUS" ? [lindex $code 2] : 1}]
    }
    dev::suite::clean $root
    # On Windows a file of the folder can stay open for a moment, and a
    # folder that stays is no harm to the run (#2430).
    catch {file delete -force $root $root.args $root.tmp}
    if {[dict get $cfg times]} {
        puts stderr [format {%7d ms  %s} [expr {[clock milliseconds] - $t0}] $file]
    }
    variable running
    incr running -1
    finish $cfg $file $buf $rc
}

# The output of a file from the outputs of its parts: all lines, then one
# line of counts. With no counts in one part the file has none.
proc dev::suite::joinParts {raws} {
    set sum {0 0 0}
    set out {}
    set whole 1
    foreach raw $raws {
        if {[regexp {^pass (\d+) fail (\d+) skip (\d+)} [counts $raw] - p x s]} {
            set sum [lmap a $sum b [list $p $x $s] {expr {$a + $b}}]
        } else {set whole 0}
        foreach line [split $raw \n] {
            if {![regexp {^pass [0-9]+ fail} $line]} {lappend out $line}
        }
    }
    if {$whole} {lappend out [format {pass %d fail %d skip %d} {*}$sum]}
    join $out \n
}

proc dev::suite::finish {cfg file raw rc} {
    variable results
    variable queue
    variable partsFile
    variable parts
    variable partRaws
    variable partRc
    if {$file eq $partsFile} {
        # The last part to end gives the result of the file.
        lappend partRaws $raw
        if {$rc} {set partRc $rc}
        if {[llength $partRaws] < $parts} return
        set raw [joinParts $partRaws]
        set rc $partRc
    }
    set first [expr {![dict exists $results $file]}]
    if {!$first && [lindex [counts [dict get $results $file raw]] 1] >= [lindex [counts $raw] 1]} {
        # The run before has more passes: keep it.
    } else {
        dict set results $file [dict create raw $raw rc $rc]
    }
    if {$first && [flakyFail $file $raw]} {
        set queue [linsert $queue 0 [list $file serial]]
    }
    pump $cfg
}

proc dev::suite::pump {cfg} {
    variable queue
    variable running
    while {[llength $queue] > 0} {
        lassign [lindex $queue 0] file kind
        if {$kind eq "serial" ? $running > 0 : $running >= [dict get $cfg jobs]} return
        set queue [lrange $queue 1 end]
        variable partsFile
        variable parts
        if {$file eq $partsFile} {
            set ::dev::suite::partRaws {}
            set ::dev::suite::partRc 0
            for {set k 0} {$k < $parts} {incr k} {start $cfg $file $k}
            return
        }
        start $cfg $file
        if {$kind eq "serial"} return
    }
    if {$running == 0} {set ::dev::suite::done 1}
}

# ---- The subcommands -------------------------------------------------

dev::sub suite run {
    Run test files of the Tcl source on ztcl, and print the counts of each
    file and the totals. With no file and no -all, it runs the 37 core
    files.
} {
    -runner  ""          "the runner (default zig-out/bin/ztcl, from zig build -Dcext=true)"
    -tag     core-9-1-0  "the Tcl release of the tests; a tag of Tcl 9 runs with --tcl 9.1"
    -tests   ""          "a folder of test files, in place of -tag"
    -all     flag        "run each .test file of the folder"
    -j       1           "the count of files that run at one time; 0 is one for each core"
    -jit     flag        "compile each proc before its first run, tier 1 only"
    -jit2    flag        "compile each proc before its first run, and each loop after 2 passes"
    -nojit   flag        "run with no JIT"
    -plain   flag        "run without the test commands of src/cli/testcmds.zig"
    -noinline flag       "run each command in its plain form"
    -gc      ""          "start a collection at each Nth allocation"
    -out     ""          "write file, pass, fail, skip, status, and the skip reasons to this file"
    -records ""          "write one line for each test to this file: file, kind, name, detail"
    -times   flag        "print the time of each file to stderr"
    -pipeline 60         "run each Nth test of httpPipeline.test; 1 is all of them, for some minutes"
    files... ""          "test files, such as string.test"
} {
    set serialFiles [concat $::dev::suite::serial $::dev::suite::partsFile]
    if {![string is integer -strict $pipeline] || $pipeline < 1} {dev::fail "-pipeline needs a count, 1 or more"}
    set ::dev::suite::parts [expr {$pipeline == 1 ? 64 : 16}]
    # The `ztcl` program, the options, and the folder of the tests.
    if {$runner eq ""} {
        # The programs of Windows end in .exe.
        set x [expr {$::tcl_platform(platform) eq "windows" ? ".exe" : ""}]
        # The `ztcl` program of `zig build -Dcext=true`, with
        # --test-commands. The C API gives the test commands that call it
        # (src/cli/testcmds_capi.zig).
        set runner [dev::path zig-out bin ztcl$x]
    }
    set runner [file normalize $runner]
    if {![file exists $runner]} {dev::fail "no runner $runner: zig build -Dcext=true"}
    # The test commands of the suite (src/cli/testcmds.zig).
    set opts [expr {$plain ? {} : {--test-commands}}]
    if {$jit} {lappend opts --jit-threshold 0 --no-jit-tier2}
    if {$jit2} {lappend opts --jit-threshold 0 --jit-tier2-count 2}
    if {$nojit} {lappend opts --no-jit}
    if {$noinline} {lappend opts --no-inline}
    if {$gc ne ""} {lappend opts --gc-stress $gc}
    lappend opts --tcl [expr {[string match core-9-* $tag] ? "9.1" : "8.6"}]
    if {$tests eq ""} {
        set src [string trim [dev::run -quiet -log fetch-tcl [info nameofexecutable] [dev::path tools fetch fetch-tcl.tcl] $tag]]
        set tests [file join [lindex [split $src \n] end] tests]
    }
    if {$all} {
        set files [lmap f [lsort [glob -directory $tests *.test]] {file tail $f}]
    } elseif {[llength $files] == 0} {
        set files $::dev::suite::core
    }
    if {![string is integer -strict $j] || $j < 0} {dev::fail "-j needs a count, 0 or more"}
    if {$j == 0 && [catch {exec nproc} j] && [catch {exec sysctl -n hw.ncpu} j]} {set j 4}

    # The temp folder, and the scripts that the runs load first.
    set tmp [file join [dev::tmpRoot] ztcl-suite-[pid]]
    file mkdir $tmp
    set extra {}
    if {$records ne ""} {
        dev::write [file join $tmp record.tcl] "set tt_record 1\n"
        lappend extra [file join $tmp record.tcl]
    }
    if {$::tcl_platform(platform) eq "windows"} {
        # The list of tests that hang on the host (tt_hangs of tools/suite/tcltest.tcl).
        dev::write [file join $tmp host.tcl] "set tt_host windows\n"
        lappend extra [file join $tmp host.tcl]
    }
    set cfg [dict create runner $runner opts $opts tests $tests jobs $j \
        tmp $tmp extra $extra times $times pipeline $pipeline]

    # The runs.
    set ::dev::suite::results [dict create]
    set ::dev::suite::running 0
    set ::dev::suite::seq 0
    set ::dev::suite::queue [concat \
        [lmap f $files {if {$f in $serialFiles} continue; list $f}] \
        [lmap f $files {if {$f ni $serialFiles} continue; list $f serial}]]
    dev::suite::pump $cfg
    if {![info exists ::dev::suite::done]} {vwait ::dev::suite::done}
    if {[info exists ::dev::suite::server]} {
        catch {close [lindex $::dev::suite::server 0]}
        unset ::dev::suite::server
    }
    file delete -force $tmp

    # The report, in the order of the files.
    foreach path [list $out $records] {
        if {$path ne ""} {dev::write $path ""}
    }
    set total {0 0 0}
    foreach f $files {
        set raw [dict get $::dev::suite::results $f raw]
        set rc [dict get $::dev::suite::results $f rc]
        set line [dev::suite::counts $raw]
        puts [format {%-16s %s} $f [expr {$line ne "" ? $line : "no result (the file stopped early or crashed, status $rc)"}]]
        lassign {0 0 0} p x y
        if {$line ne ""} {lassign $line - p - x - y}
        set total [lmap a $total b [list $p $x $y] {expr {$a + $b}}]
        if {$out ne ""} {
            set lines [list [join [list $f $p $x $y $rc] \t]]
            foreach l [split $raw \n] {
                if {[string match "skipped\t*" $l]} {lappend lines $f\t$l}
            }
            dev::write $out [join $lines \n]\n -append
        }
        if {$records ne ""} {
            set lines [lmap l [split $raw \n] {
                if {![string match "tt\t*" $l]} continue
                string cat $f \t [string range $l 3 end]
            }]
            if {[llength $lines]} {dev::write $records [join $lines \n]\n -append}
        }
    }
    puts [format {%-16s pass %d fail %d skip %d} total {*}$total]
}

dev::sub suite compare {
    Compare the records of a run with no JIT and of a run with the JIT,
    test by test. A file with a test of another kind runs again, alone, in
    both modes, up to -again times, and only a test that differs the same
    way in each of these runs is a fault of the JIT. A test that is
    missing from the records of a run again is a fault at once. The tests
    of FLAKY, of the loose files, and of socket.test are left out; a loose
    file may differ by a few passes. Prints each test that differs, and
    fails on a fault.
} {
    -again   3           "the runs alone of a file with a difference; a fault differs the same way in each"
    -runner  ""          "the runner of the runs again (default zig-out/bin/ztcl)"
    -tag     core-9-1-0  "the Tcl release of the tests"
    -tests   ""          "a folder of test files, in place of -tag"
    -jit     flag        "the second run was with -jit"
    -jit2    flag        "the second run was with -jit2"
    files... ""          "the records of the run with no JIT, then of the run with the JIT"
} {
    if {[llength $files] != 2} {dev::fail "give two files of records: the run with no JIT, then the run with the JIT"}
    if {$jit + $jit2 != 1} {dev::fail "give -jit or -jit2: the mode of the second run"}
    if {![string is integer -strict $again] || $again < 1} {dev::fail "-again must be a count of 1 or more"}
    set mode [expr {$jit ? "-jit" : "-jit2"}]
    lassign [lmap f $files {dev::suite::readRecords $f}] a b
    if {![dict size $a] || ![dict size $b]} {dev::fail "a file of records is empty: run the suite with -records"}
    set faults 0
    foreach l [dev::suite::looseDiffer $a $b] {
        lassign $l file na nb
        puts "$file: $na passes with no JIT, $nb with $mode"
        incr faults
    }
    set first [dev::suite::differ $a $b]
    foreach d $first {
        lassign $d file name ka kb
        puts "$file $name: $ka with no JIT, $kb with $mode"
    }
    # Each file with a difference runs again, alone, in both modes, until
    # no test differs the same way in each run, or -again runs.
    set common [list -tag $tag]
    if {$tests ne ""} {set common [list -tests $tests]}
    if {$runner ne ""} {lappend common -runner $runner}
    set tmp [file join [dev::tmpRoot] ztcl-compare-[pid]]
    file mkdir $tmp
    foreach file [lsort -unique [lmap d $first {lindex $d 0}]] {
        set names {}
        foreach d $first {
            if {[lindex $d 0] eq $file} {lappend names [lindex $d 1]}
        }
        set ra [file join $tmp none.tsv]
        set rb [file join $tmp jit.tsv]
        set runs {}
        for {set i 1} {$i <= $again} {incr i} {
            file delete -force $ra $rb
            foreach {m rec} [list -nojit $ra $mode $rb] {
                catch {exec [info nameofexecutable] [dev::path tools dev.tcl] suite run $file $m -records $rec {*}$common 2>@1} out
                puts "$file alone $i of $again, $m: [lindex [split [string trim $out] \n] end]"
            }
            set na [expr {[file exists $ra] ? [dev::suite::readRecords $ra] : {}}]
            set nb [expr {[file exists $rb] ? [dev::suite::readRecords $rb] : {}}]
            lappend runs [dev::suite::again $file $names $na $nb $mode]
            lassign [dev::suite::steady $runs] broken steady
            if {[llength $broken] || ![llength $steady]} break
        }
        set lines $broken
        if {[llength $runs] == $again} {lappend lines {*}$steady}
        foreach line $lines {
            puts "$line ([llength $runs] of $again runs)"
            incr faults
        }
        # A test that differed in some runs alone but in each is no
        # fault, yet a true fault of the JIT can come only now and then:
        # a warning of GitHub names it, so that a name that comes back
        # in other runs shows.
        foreach line [dev::suite::seldom $runs $lines] {
            lassign $line text n
            set w "[string map {"FAULT " "" ", alone too" ""} $text] (in $n of [llength $runs] runs alone)"
            puts "differed now and then: $w"
            if {[info exists ::env(GITHUB_ACTIONS)]} {
                puts "::warning title=The JIT differed now and then::[string map {% %25 \r %0D \n %0A} $w]"
            }
        }
        file delete -force $ra $rb
    }
    file delete -force $tmp
    if {$faults} {dev::fail "$faults faults: a test differs the same way in each run alone, or did not run again"}
    puts "[llength $first] tests differed in the full runs, and none differs the same way in each run alone"
}
